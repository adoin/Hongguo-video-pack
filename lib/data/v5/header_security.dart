// SPDX-License-Identifier: GPL-3.0-only
// Minimal caller-owned message construction. Wire types and uncollected
// sentinels come from the official descriptors/native synthetic observations.
// This is not a claim that every optional telemetry field has been reproduced.
import 'dart:async';
import 'dart:convert';
import 'dart:io' show pid;
import 'dart:math';
import 'dart:typed_data';

import 'envelope.dart';
import 'envelope_cipher.dart';
import 'installation.dart';
import 'model_source.dart';
import 'sdk_license.dart';
import 'signing.dart';
import 'source_profile.dart';
import 'wire.dart';

typedef V5SessionPreparation =
    Future<V5SigningSession> Function(V5Installation installation);
typedef V5Field13Provider = FutureOr<List<int>> Function(V5RequestInput input);
typedef V5LadonProvider = FutureOr<String> Function(int khronos);

/// A snapshot from this installation's own accepted SDK exchange.
/// Transport mode is explicit: status 202 alone has not established its bits.
final class V5SigningSession {
  V5SigningSession({
    required this.deviceId,
    required this.installId,
    required this.ticket,
    required this.statusCode,
    required this.mode,
    this.cachedDeviceTicket = '',
    List<int> exchangeReport = const [],
    Map<int, int> environmentNumbers = const {},
  }) : exchangeReport = Uint8List.fromList(exchangeReport).asUnmodifiableView(),
       environmentNumbers = Map.unmodifiable(environmentNumbers) {
    if (![
          deviceId,
          installId,
        ].every((v) => RegExp(r'^[1-9]\d{15,19}$').hasMatch(v)) ||
        (statusCode != 200 && statusCode != 202) ||
        ticket.isEmpty ||
        [
          ticket,
          cachedDeviceTicket,
        ].any((v) => v.length > 4096 || v.contains('\u0000')) ||
        exchangeReport.length > 4096 ||
        exchangeReport.any((v) => v < 0 || v > 255) ||
        environmentNumbers.keys.any(
          (v) => !_environmentScalarFields.contains(v),
        )) {
      throw ArgumentError('Invalid SDK signing snapshot');
    }
    WireMessage.decode(exchangeReport);
  }

  final String deviceId, installId, ticket, cachedDeviceTicket;
  final int statusCode;
  final V5GorgonMode mode;

  /// An independently established exchange-status submessage, or the native
  /// empty/uncollected message. No status enum or lifetime is guessed here.
  final Uint8List exchangeReport;
  final Map<int, int> environmentNumbers;

  bool matches(V5Installation installation) =>
      deviceId == installation.visitor.deviceId &&
      installId == installation.visitor.installId;

  @override
  String toString() => 'V5SigningSession([redacted])';
}

const _environmentScalarFields = {
  1,
  2,
  3,
  4,
  5,
  15,
  16,
  17,
  18,
  19,
  20,
  21,
  22,
  23,
  24,
};

/// Builds a minimally collected message. Unknown diagnostic JSON, body-token
/// hashes and platform-derived flags are omitted rather than copied from a HAR.
final class V5MessageBuilder {
  V5MessageBuilder({
    required this.profile,
    required this.license,
    required List<int> magic,
    int? processId,
  }) : _magic = Uint8List.fromList(magic).asUnmodifiableView(),
       processId = processId ?? pid {
    if (magic.length != 16 ||
        magic.any((v) => v < 0 || v > 255) ||
        license.appId != '8662' ||
        this.processId <= 0 ||
        this.processId > 0x7fffffff) {
      throw ArgumentError('Invalid v5 message profile');
    }
  }

  static const sdkVersion = 'v04.10.03-ml-android';
  static const sdkBuild = 'v04.10.03.04-bugfix';
  static const sdkVersionCode = 67764992;
  static const _unsetText = '!notset!';
  static const _unsetNumber = -999999;
  static const _unsetStatistic = 694367;
  final V5SourceProfile profile;
  final DecodedSdkLicense license;
  final Uint8List _magic;
  final int processId;

  Uint8List build({
    required V5RequestInput input,
    required V5Installation installation,
    required V5SigningSession session,
    required List<int> field13,
    required int messageNonce,
    required int sequence,
  }) {
    if (!session.matches(installation) ||
        field13.length != 20 ||
        field13.any((v) => v < 0 || v > 255) ||
        messageNonce < 0 ||
        messageNonce > 0x7fffffff ||
        sequence < 1 ||
        sequence > 0x7fffffff) {
      throw ArgumentError('Invalid bound signing context');
    }
    final statistics = WireWriter()
      ..signed(1, BigInt.from(sequence))
      ..signed(2, BigInt.from(_unsetStatistic))
      ..signed(3, BigInt.from(_unsetStatistic))
      ..signed(5, BigInt.from(_unsetStatistic));
    final environment = WireWriter()
      ..string(6, sdkBuild)
      ..signed(7, BigInt.from(processId))
      ..bytes(12, _device(installation, session))
      ..bytes(13, session.exchangeReport);
    final numbers = <int, int>{15: 1, ...session.environmentNumbers};
    for (final field in numbers.keys.toList()..sort()) {
      final value = numbers[field]!;
      if (value != 0) environment.signed(field, BigInt.from(value));
    }
    return encodeV5MedusaMessage({
      1: _magic,
      2: 5,
      3: messageNonce,
      4: license.appId,
      5: installation.visitor.deviceId,
      6: '${license.licenseId}',
      7: V5SourceProfile.appVersion,
      8: sdkVersion,
      9: sdkVersionCode,
      10: [session.mode.first, session.mode.second, 0, 0, 0, 0, 0, 0],
      12: input.khronos,
      13: field13,
      14: input.querySm3.sublist(0, 6),
      15: statistics.finish(),
      16: session.ticket,
      17: input.khronos.toSigned(32),
      20: 'none',
      21: 312,
      23: environment.finish(),
    });
  }

  Uint8List _device(V5Installation installation, V5SigningSession session) {
    final text = <int, String>{
      for (final field in [
        3,
        4,
        5,
        6,
        11,
        12,
        13,
        15,
        22,
        30,
        31,
        32,
        33,
        34,
        35,
        36,
        37,
      ])
        field: _unsetText,
      3: license.appId,
      4: installation.visitor.deviceId,
      5: session.cachedDeviceTicket.isEmpty
          ? _unsetText
          : session.cachedDeviceTicket,
      // These source properties belong to the same declared environment used
      // for registration/query/UA, not to a captured phone's identity.
      22: profile.osVersion,
      30: profile.model,
      31: profile.brand,
      34: profile.manufacturer,
    };
    final numbers = <int, int>{
      1: 1,
      for (final field in [7, 8, 9, 10, 14, 23, 24, 25, 27, 29, 38])
        field: _unsetNumber,
      24: profile.osApi,
    };
    final writer = WireWriter();
    for (var field = 1; field <= 40; field++) {
      if (text.containsKey(field)) {
        writer.string(field, text[field]!);
      } else if (numbers.containsKey(field)) {
        writer.signed(field, BigInt.from(numbers[field]!));
      } else if (field >= 16 && field <= 21) {
        final bytes = ByteData(4)
          ..setFloat32(0, _unsetNumber.toDouble(), Endian.little);
        writer.fixed(field, bytes.buffer.asUint8List());
      }
      // Unconfirmed collected timestamps (28/40), board/product strings and
      // diagnostic flags are not invented from installation.createdAt or pid.
    }
    return writer.finish();
  }
}

/// Production integration boundary: preparation owns networking/session
/// refresh, while sign only computes the six headers from final request bytes.
final class V5HeaderSecurity implements V5RequestSecurity {
  V5HeaderSecurity({
    required V5SourceProfile profile,
    required this.license,
    required this.tables,
    required List<int> magic,
    required this.prepareSession,
    required this.field13,
    required this.ladon,
    int? processId,
    Random? random,
  }) : _profile = profile,
       _random = random ?? Random.secure(),
       _builder = V5MessageBuilder(
         profile: profile,
         license: license,
         magic: magic,
         processId: processId,
       ) {
    _signingKey = license.requireKeyMaterial('sign_key', length: 32);
  }

  final V5SourceProfile _profile;
  final DecodedSdkLicense license;
  final V5CipherTables tables;
  final V5SessionPreparation prepareSession;
  final V5Field13Provider field13;
  final V5LadonProvider ladon;
  final V5MessageBuilder _builder;
  final Random _random;
  late final Uint8List _signingKey;
  final _sessions = <String, V5SigningSession>{};
  final _preparations = <String, Future<V5SigningSession>>{};
  final _sequences = <String, int>{};
  Future<void> _signQueue = Future.value();

  String _binding(V5Installation installation) =>
      '${installation.visitor.deviceId}/${installation.visitor.installId}/${installation.cdid}';

  @override
  Future<void> prepare(V5Installation installation) async {
    final binding = _binding(installation);
    final pending = _preparations.putIfAbsent(
      binding,
      () => Future<V5SigningSession>.sync(() => prepareSession(installation)),
    );
    try {
      final session = await pending;
      if (!session.matches(installation)) {
        throw const V5SourceFailure('sdk_session', 'identity_binding');
      }
      _sessions[binding] = session;
    } catch (_) {
      _sessions.remove(binding);
      rethrow;
    } finally {
      if (identical(_preparations[binding], pending)) {
        _preparations.remove(binding);
      }
    }
  }

  @override
  Future<Map<String, String>> sign(
    V5RequestInput input,
    V5Installation installation,
  ) {
    final result = _signQueue.then((_) => _sign(input, installation));
    _signQueue = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  Future<Map<String, String>> _sign(
    V5RequestInput input,
    V5Installation installation,
  ) async {
    final binding = _binding(installation);
    final session = _sessions[binding];
    if (session == null || !session.matches(installation)) {
      throw const V5SourceFailure('signing', 'not_prepared');
    }
    final query = Uri.parse(input.url).queryParametersAll;
    final required = {
      'aid': license.appId,
      'device_id': installation.visitor.deviceId,
      'iid': installation.visitor.installId,
    };
    for (final entry in required.entries) {
      if (query[entry.key]?.length != 1 ||
          query[entry.key]!.single != entry.value) {
        throw const V5SourceFailure('signing', 'request_identity');
      }
    }
    for (final name in [
      'version_name',
      'version_code',
      'device_type',
      'device_brand',
      'os_version',
      'os_api',
    ]) {
      final values = query[name];
      if (values != null &&
          (values.length != 1 || values.single != _profile.query[name])) {
        throw const V5SourceFailure('signing', 'request_profile');
      }
    }
    final digest = await field13(input);
    if (digest.length != 20 || digest.any((v) => v < 0 || v > 255)) {
      throw const V5SourceFailure('signing', 'field13_size');
    }
    final sequence = _sequences.update(
      binding,
      (value) => value + 1,
      ifAbsent: () => 1,
    );
    final nonce = _random.nextInt(1 << 31);
    final packetNonce = _random.nextInt(1 << 31);
    final encoded = _builder.build(
      input: input,
      installation: installation,
      session: session,
      field13: digest,
      messageNonce: _random.nextInt(1 << 31),
      sequence: sequence,
    );
    final medusa = buildV5MedusaEnvelope(
      encodedMessage: encoded,
      signingKey: _signingKey,
      khronos: input.khronos,
      nonce: nonce,
      packetNonce: packetNonce,
      tables: tables,
    );
    final shortLadon = await ladon(input.khronos);
    try {
      if (base64Decode(shortLadon).length != 4) throw const FormatException();
    } on FormatException {
      throw const V5SourceFailure('signing', 'ladon_size');
    }
    return Map.unmodifiable({
      'x-argus': input.argus,
      'x-gorgon': v5Gorgon(
        request: input,
        mode: session.mode,
        nonce: _random.nextInt(1 << 16),
        sdkVersion: V5MessageBuilder.sdkVersionCode,
      ),
      'x-helios': v5Helios(
        khronos: input.khronos,
        appId: license.appId,
        licenseId: '${license.licenseId}',
        nonce: _random.nextInt(1 << 31),
      ),
      'x-khronos': '${input.khronos}',
      'x-ladon': shortLadon,
      'x-medusa': medusa,
    });
  }
}
