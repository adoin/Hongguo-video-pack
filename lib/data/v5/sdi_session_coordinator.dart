// SPDX-License-Identifier: GPL-3.0-only
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'sdk_exchange.dart';
import 'sdi_payload.dart';
import 'sdi_session.dart';
import 'sdi_token_response.dart';

/// A ticket verified for the caller's installation during this preparation.
/// This is the current SDI ticket, not an inferred installation snapshot ID.
class PreparedSdiSession {
  const PreparedSdiSession._({
    required this.installationBinding,
    required this.ticket,
    required this.statusCode,
    required this.verifiedAt,
  });
  final String installationBinding, ticket;
  final int statusCode;
  final DateTime verifiedAt;

  @override
  String toString() =>
      'PreparedSdiSession(statusCode: $statusCode, '
      'ticketLength: ${ticket.length})';
}

/// Connects the exchange to secure persistence and installation isolation.
///
/// No TTL has been established. Every prepare performs a fresh exchange;
/// concurrent prepares for one binding share that exchange. A stored ticket is
/// only supplied as previousTicket and is never returned after a failed refresh.
class SdiSessionCoordinator {
  SdiSessionCoordinator({
    required this.exchange,
    required this.sdkMaterialVersion,
    SdiSessionStore? store,
    DateTime Function()? clock,
  }) : store = store ?? SecureSdiSessionStore(),
       _clock = clock ?? DateTime.now {
    if (sdkMaterialVersion.isEmpty || sdkMaterialVersion.length > 512) {
      throw ArgumentError('An explicit SDK material version is required');
    }
  }

  final SdkExchange exchange;
  final String sdkMaterialVersion;
  final SdiSessionStore store;
  final DateTime Function() _clock;
  final _managers = <String, SdiSessionManager>{};
  final _inputs = <String, _InstallationInput>{};
  static const _materialVersion = 1;

  String bindingFor({
    required String deviceId,
    required String installId,
    required String cdid,
  }) {
    _validateIdentity(deviceId, installId, cdid);
    final profileKeys = exchange.profile.keys.toList()..sort();
    final materialBinding = sha256
        .convert(
          utf8.encode(
            jsonEncode([
              'hongputao.sdi.coordinator.v1',
              sdkMaterialVersion,
              exchange.licenseId,
              cdid,
              [
                for (final key in profileKeys) [key, exchange.profile[key]],
              ],
            ]),
          ),
        )
        .toString();
    return SdiSession.bindInstallation(
      applicationId: exchange.profile['aid']!,
      installationId: installId,
      deviceId: deviceId,
      sdkMaterialVersion: materialBinding,
    );
  }

  Future<PreparedSdiSession> prepare({
    required String deviceId,
    required String installId,
    required String cdid,
    Map<String, String> cookies = const {},
    String? egdi,
  }) async {
    final binding = bindingFor(
      deviceId: deviceId,
      installId: installId,
      cdid: cdid,
    );
    _inputs[binding] = _InstallationInput(
      deviceId,
      installId,
      cdid,
      cookies,
      egdi,
    );
    final manager = _managers.putIfAbsent(
      binding,
      () => SdiSessionManager(
        installationBinding: binding,
        materialVersion: _materialVersion,
        store: store,
        clock: _clock,
        exchange: (previous) => _refresh(binding, previous),
      ),
    );
    // Deliberately revalidate, including after process restart. Do not invent a
    // validity window from response fields whose meaning has not been verified.
    final session = await manager.ensure(forceRefresh: true);
    final material = _TicketMaterial.decode(session.material);
    return PreparedSdiSession._(
      installationBinding: binding,
      ticket: material.ticket,
      statusCode: material.code,
      verifiedAt: session.acquiredAt,
    );
  }

  Future<void> invalidate({
    required String deviceId,
    required String installId,
    required String cdid,
  }) async {
    final binding = bindingFor(
      deviceId: deviceId,
      installId: installId,
      cdid: cdid,
    );
    final manager = _managers[binding];
    if (manager == null) {
      await store.delete(binding);
    } else {
      await manager.invalidate();
    }
  }

  Future<SdiSession> _refresh(String binding, SdiSession? previous) async {
    final input = _inputs[binding]!;
    final prior = previous == null
        ? ''
        : _TicketMaterial.decode(previous.material).ticket;
    final SdiTokenResponse response;
    try {
      response = await exchange.exchange(
        deviceId: input.deviceId,
        installId: input.installId,
        cdid: input.cdid,
        egdi: input.egdi,
        cookies: input.cookies,
        previousTicket: prior,
      );
    } on SdkExchangeFailure catch (failure) {
      throw SdiSessionFailure(
        'sdk_${failure.stage}'
        '${failure.httpStatus == null ? '' : '_${failure.httpStatus}'}',
      );
    } on SdiTokenFailure catch (failure) {
      throw SdiSessionFailure(
        'token_${failure.stage}'
        '${failure.statusCode == null ? '' : '_${failure.statusCode}'}',
      );
    } on SdiPayloadFailure catch (failure) {
      throw SdiSessionFailure('payload_${failure.stage}');
    }
    response.requireAccepted();
    return SdiSession(
      installationBinding: binding,
      materialVersion: _materialVersion,
      material: utf8.encode(
        jsonEncode({
          'format': 1,
          'ticket': response.ticket,
          'code': response.statusCode,
        }),
      ),
      acquiredAt: _clock().toUtc(),
      // Unknown lifetime remains null; persistence is not proof of validity.
    );
  }

  static void _validateIdentity(
    String deviceId,
    String installId,
    String cdid,
  ) {
    if (![
          deviceId,
          installId,
        ].every((v) => RegExp(r'^[1-9]\d{15,19}$').hasMatch(v)) ||
        !RegExp(r'^[a-fA-F0-9-]{36}$').hasMatch(cdid)) {
      throw ArgumentError('Invalid SDK installation identity');
    }
  }
}

class _InstallationInput {
  _InstallationInput(
    this.deviceId,
    this.installId,
    this.cdid,
    Map<String, String> cookies,
    this.egdi,
  ) : cookies = Map.unmodifiable(cookies);
  final String deviceId, installId, cdid;
  final String? egdi;
  final Map<String, String> cookies;
}

class _TicketMaterial {
  const _TicketMaterial(this.ticket, this.code);
  final String ticket;
  final int code;
  static _TicketMaterial decode(List<int> bytes) {
    try {
      final value = jsonDecode(utf8.decode(bytes));
      if (value is! Map<String, dynamic> ||
          value['format'] != 1 ||
          value['ticket'] is! String ||
          value['code'] is! int) {
        throw const FormatException('Invalid stored SDK ticket');
      }
      final ticket = value['ticket'] as String;
      final code = value['code'] as int;
      if (ticket.isEmpty ||
          ticket.length > 4096 ||
          ticket.contains('\u0000') ||
          (code != 200 && code != 202)) {
        throw const FormatException('Invalid stored SDK ticket');
      }
      return _TicketMaterial(ticket, code);
    } on Object {
      throw const SdiSessionFailure('stored_ticket_format');
    }
  }
}
