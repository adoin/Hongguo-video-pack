// SPDX-License-Identifier: GPL-3.0-only
// Application lifecycle policy, not a claim about an undocumented SDK lifetime.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Confirmed session material returned by the independently implemented parser.
///
/// The exchange must establish business success before constructing this record.
/// Expiry remains unknown unless confirmed by the protocol. An HTTP response or
/// an encrypted envelope alone is insufficient.
/// [acquiredAt] is a local clock reading; a known [expiresAt] must come from
/// verified protocol semantics. Unknown expiry requires a new exchange for
/// every subsequent use. There is deliberately no guessed default lifetime.
class SdiSession {
  SdiSession({
    required this.installationBinding,
    required this.materialVersion,
    required List<int> material,
    required this.acquiredAt,
    this.expiresAt,
  }) : _material = Uint8List.fromList(material) {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(installationBinding) ||
        materialVersion <= 0 ||
        materialVersion > 0xffff ||
        material.isEmpty ||
        material.length > maximumMaterialBytes ||
        material.any((byte) => byte < 0 || byte > 255) ||
        acquiredAt.millisecondsSinceEpoch < 0 ||
        (expiresAt != null && !expiresAt!.isAfter(acquiredAt))) {
      throw const SdiSessionFailure('invalid_session');
    }
  }

  static const maximumMaterialBytes = 65536;
  final String installationBinding;
  final int materialVersion;
  final Uint8List _material;
  final DateTime acquiredAt;
  final DateTime? expiresAt;

  Uint8List get material => Uint8List.fromList(_material);

  bool isUsableAt(DateTime now) =>
      expiresAt != null &&
      !now.isBefore(acquiredAt) &&
      now.isBefore(expiresAt!);

  /// Identity changes cannot silently reuse the previous installation's ticket.
  static String bindInstallation({
    required String applicationId,
    required String installationId,
    required String deviceId,
    required String sdkMaterialVersion,
  }) {
    if ([
      applicationId,
      installationId,
      deviceId,
      sdkMaterialVersion,
    ].any((s) => s.isEmpty)) {
      throw ArgumentError('SDI installation binding requires registered IDs');
    }
    return sha256
        .convert(
          utf8.encode(
            jsonEncode([
              'hongputao.sdi.installation.v1',
              applicationId,
              installationId,
              deviceId,
              sdkMaterialVersion,
            ]),
          ),
        )
        .toString();
  }

  String _serialize() => jsonEncode({
    'format': 1,
    'binding': installationBinding,
    'materialVersion': materialVersion,
    'material': base64Encode(_material),
    'acquiredAt': acquiredAt.toUtc().millisecondsSinceEpoch,
    'expiresAt': expiresAt?.toUtc().millisecondsSinceEpoch,
  });

  static SdiSession _deserialize(String source) {
    try {
      if (source.length > 100000) {
        throw const SdiSessionFailure('stored_session_size');
      }
      final value = jsonDecode(source);
      if (value is! Map<String, dynamic> || value['format'] != 1) {
        throw const SdiSessionFailure('stored_session_version');
      }
      return SdiSession(
        installationBinding: value['binding'] as String,
        materialVersion: value['materialVersion'] as int,
        material: base64Decode(value['material'] as String),
        acquiredAt: DateTime.fromMillisecondsSinceEpoch(
          value['acquiredAt'] as int,
          isUtc: true,
        ),
        expiresAt: value['expiresAt'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(
                value['expiresAt'] as int,
                isUtc: true,
              ),
      );
    } on SdiSessionFailure {
      rethrow;
    } on Object {
      throw const SdiSessionFailure('stored_session_format');
    }
  }
}

abstract interface class SdiSessionStore {
  Future<SdiSession?> read(String installationBinding);
  Future<void> write(SdiSession session);
  Future<void> delete(String installationBinding);
}

/// Android Keystore / Windows DPAPI, using this project's audited backend.
class SecureSdiSessionStore implements SdiSessionStore {
  SecureSdiSessionStore({FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            wOptions: WindowsOptions(useBackwardCompatibility: false),
          );

  final FlutterSecureStorage _storage;

  String _key(String binding) {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(binding)) {
      throw const SdiSessionFailure('invalid_binding');
    }
    return 'hongputao.sdi.v1.$binding';
  }

  @override
  Future<SdiSession?> read(String installationBinding) async {
    final value = await _storage.read(key: _key(installationBinding));
    if (value == null) return null;
    final session = SdiSession._deserialize(value);
    if (session.installationBinding != installationBinding) {
      throw const SdiSessionFailure('stored_binding_mismatch');
    }
    return session;
  }

  @override
  Future<void> write(SdiSession session) => _storage.write(
    key: _key(session.installationBinding),
    value: session._serialize(),
  );

  @override
  Future<void> delete(String installationBinding) =>
      _storage.delete(key: _key(installationBinding));
}

/// Exchanges are local to this registered installation. Implementations may
/// reuse [previous] only as permitted by the confirmed SDI refresh protocol.
typedef SdiExchange = Future<SdiSession> Function(SdiSession? previous);

/// A single installation's persisted SDK session, with coalesced refreshes.
class SdiSessionManager {
  SdiSessionManager({
    required this.installationBinding,
    required this.materialVersion,
    required this.store,
    required this.exchange,
    this.refreshBefore = Duration.zero,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(installationBinding) ||
        materialVersion <= 0 ||
        materialVersion > 0xffff ||
        refreshBefore.isNegative) {
      throw ArgumentError('Invalid SDI session manager configuration');
    }
  }

  final String installationBinding;
  final int materialVersion;
  final SdiSessionStore store;
  final SdiExchange exchange;
  final Duration refreshBefore;
  final DateTime Function() _clock;
  SdiSession? _session;
  Future<SdiSession>? _pending;
  Future<void>? _invalidating;
  bool _loaded = false;
  int _generation = 0;

  Future<SdiSession> ensure({bool forceRefresh = false}) {
    final invalidating = _invalidating;
    if (invalidating != null) {
      return invalidating.then((_) => ensure(forceRefresh: forceRefresh));
    }
    // An in-progress refresh is shared even when callers request forced refresh.
    final pending = _pending;
    if (pending != null) return pending;
    final operation = _ensure(forceRefresh, _generation);
    _pending = operation;
    operation.then<void>(
      (_) {
        if (identical(_pending, operation)) _pending = null;
      },
      onError: (Object _, StackTrace stack) {
        if (identical(_pending, operation)) _pending = null;
      },
    );
    return operation;
  }

  Future<SdiSession> _ensure(bool forceRefresh, int generation) async {
    if (!_loaded) {
      final restored = await _redacted(
        'store_read',
        () => store.read(installationBinding),
      );
      _checkGeneration(generation);
      if (restored != null) _checkBinding(restored);
      _session = restored;
      _loaded = true;
    }
    final previous = _session;
    final now = _clock();
    if (!forceRefresh &&
        previous != null &&
        previous.isUsableAt(now) &&
        now.add(refreshBefore).isBefore(previous.expiresAt!)) {
      return previous;
    }
    final replacement = await _redacted('exchange', () => exchange(previous));
    _checkGeneration(generation);
    _checkBinding(replacement);
    final completedAt = _clock();
    if (replacement.acquiredAt.isAfter(completedAt) ||
        (replacement.expiresAt == null &&
            replacement.acquiredAt.isBefore(now)) ||
        (replacement.expiresAt != null &&
            !replacement.isUsableAt(completedAt))) {
      throw const SdiSessionFailure('exchange_session_expired');
    }
    // Preserve the previous record if network, validation, or persistence fails.
    await _redacted('store_write', () => store.write(replacement));
    _checkGeneration(generation);
    _session = replacement;
    return replacement;
  }

  /// Awaiting invalidation also prevents an older exchange resurrecting state.
  Future<void> invalidate() {
    final pending = _invalidating;
    if (pending != null) return pending;
    final operation = _invalidate();
    _invalidating = operation;
    operation.then<void>(
      (_) {
        if (identical(_invalidating, operation)) _invalidating = null;
      },
      onError: (Object _, StackTrace stack) {
        if (identical(_invalidating, operation)) _invalidating = null;
      },
    );
    return operation;
  }

  Future<void> _invalidate() async {
    _generation++;
    _session = null;
    _loaded = true;
    final pending = _pending;
    if (pending != null) {
      try {
        await pending;
      } on Object {
        /* Delete still must run. */
      }
    }
    await _redacted('store_delete', () => store.delete(installationBinding));
  }

  void _checkGeneration(int expected) {
    if (_generation != expected) {
      throw const SdiSessionFailure('superseded_exchange');
    }
  }

  void _checkBinding(SdiSession value) {
    if (value.installationBinding != installationBinding) {
      throw const SdiSessionFailure('installation_mismatch');
    }
    if (value.materialVersion != materialVersion) {
      throw const SdiSessionFailure('material_version');
    }
  }

  Future<T> _redacted<T>(String stage, Future<T> Function() action) async {
    try {
      return await action();
    } on SdiSessionFailure {
      rethrow;
    } on Object {
      // Transport/storage exceptions may embed a body or value. The stage is
      // sufficient here; lower layers own their separately redacted diagnostics.
      throw SdiSessionFailure(stage);
    }
  }
}

class SdiSessionFailure implements Exception {
  const SdiSessionFailure(this.stage);
  final String stage;

  @override
  String toString() => 'SdiSessionFailure($stage)';
}
