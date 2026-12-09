// SPDX-License-Identifier: GPL-3.0-only
import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'sdi_payload.dart';
import 'sdi_request.dart';
import 'sdi_token_response.dart';

/// Caller-selected signing policy. An empty result is an explicit unsigned
/// probe; the exchange never falls back to it after a signing/request failure.
typedef SdiHeadersProvider =
    Future<Map<String, String>> Function(SdiSigningInput input);

class SdiSigningInput {
  SdiSigningInput(this.uri, List<int> body, this.createdAt)
    : body = Uint8List.fromList(body).asUnmodifiableView();
  final Uri uri;
  final Uint8List body;
  final DateTime createdAt;
  int get khronos => createdAt.millisecondsSinceEpoch ~/ 1000;
  @override
  String toString() => 'SdiSigningInput([request redacted])';
}

/// Bounded exchange using only this installation's own registration and ticket.
/// A successful response is not itself a claim of playback or TTL validation.
class SdkExchange {
  SdkExchange({
    required this.client,
    required this.codec,
    required this.licenseId,
    required Map<String, String> profile,
    required this.headersForRequest,
    DateTime Function()? clock,
    Random? randomness,
  }) : profile = Map.unmodifiable(profile),
       _clock = clock ?? DateTime.now,
       _random = randomness ?? Random.secure() {
    if (licenseId <= 0 ||
        licenseId > 0xffffffff ||
        profile['aid'] != '8662' ||
        [
          'device_id',
          'did',
          'iid',
          'cdid',
          'klink_egdi',
        ].any(profile.containsKey)) {
      throw ArgumentError('Invalid SDK exchange material or profile binding');
    }
    for (final key in [
      'version_name',
      'version_code',
      'update_version_code',
      'channel',
    ]) {
      if (profile[key]?.isNotEmpty != true) {
        throw ArgumentError('Missing SDK profile field: $key');
      }
    }
  }
  final http.Client client;
  final SdiType2Codec codec;
  final int licenseId;
  final Map<String, String> profile;
  final SdiHeadersProvider headersForRequest;
  final DateTime Function() _clock;
  final Random _random;
  static const host = 'mssdk3-normal-lf.zijieapi.com';
  static const path = '/sdi/get_token';
  static const timeout = Duration(seconds: 25);

  Future<SdiTokenResponse> exchange({
    required String deviceId,
    required String installId,
    required String cdid,
    required Map<String, String> cookies,
    String previousTicket = '',
    String? egdi,
  }) async {
    if (!RegExp(r'^[1-9]\d{15,19}$').hasMatch(installId) ||
        !RegExp(r'^[a-fA-F0-9-]{36}$').hasMatch(cdid) ||
        (egdi != null &&
            !RegExp(r'^[A-Za-z0-9+/_=-]{1,256}$').hasMatch(egdi)) ||
        cookies.length > 16 ||
        cookies.entries.any(
          (e) =>
              !RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(e.key) ||
              e.value.length > 4096 ||
              RegExp(r'[;\r\n]').hasMatch(e.value),
        )) {
      throw ArgumentError('Invalid SDK exchange installation state');
    }
    final now = _clock().toUtc();
    final inner = SdiRequestPayload(
      profile: profile,
      deviceId: deviceId,
      previousTicket: previousTicket,
    ).encode();
    final body = codec.encodeRequest(
      inner,
      nonce: List.generate(4, (_) => _random.nextInt(256)),
      createdAt: now,
    );
    final uri = Uri.https(host, path, {
      ...profile,
      'lc_id': '$licenseId',
      'platform': 'android',
      'sdk_ver': SdiRequestPayload.sdkVersion,
      'sdk_ver_code': '${SdiRequestPayload.sdkVersionCode}',
      'app_ver': profile['version_name']!,
      'client_type': 'inhouse',
      'region_type': 'ml',
      'mode': '2',
      'full_update_version_code': profile['update_version_code']!,
      'did': deviceId,
      'device_id': deviceId,
      'iid': installId,
      'cdid': cdid,
      'klink_egdi': ?egdi,
      '_rticket': '${now.millisecondsSinceEpoch}',
    });
    final input = SdiSigningInput(uri, body, now);
    final Map<String, String> security;
    try {
      security = await headersForRequest(input).timeout(timeout);
    } catch (_) {
      throw const SdkExchangeFailure('signing');
    }
    const allowedHeaders = {
      'x-argus',
      'x-gorgon',
      'x-helios',
      'x-khronos',
      'x-ladon',
      'x-medusa',
      'x-tt-dt',
      'lc',
    };
    if (security.entries.any(
          (e) =>
              !allowedHeaders.contains(e.key) ||
              e.value.isEmpty ||
              e.value.length > 16384 ||
              RegExp(r'[\r\n]').hasMatch(e.value),
        ) ||
        (security.containsKey('x-khronos') &&
            security['x-khronos'] != '${input.khronos}')) {
      throw const SdkExchangeFailure('signing_headers');
    }
    final request = http.Request('POST', uri)
      ..followRedirects = false
      ..bodyBytes = body;
    request.headers.addAll({
      'accept': '*/*',
      'content-type': 'application/octet-stream',
      'user-agent': 'ByteDance-MSSDK',
      'x-ss-stub': md5.convert(body).toString().toUpperCase(),
      'x-ss-req-ticket': '${now.millisecondsSinceEpoch}',
      if (cookies.isNotEmpty)
        'cookie': cookies.entries.map((e) => '${e.key}=${e.value}').join('; '),
      ...security,
    });
    try {
      final response = await client.send(request).timeout(timeout);
      if (response.statusCode != 200) {
        await response.stream.listen(null).cancel();
        throw SdkExchangeFailure('http', httpStatus: response.statusCode);
      }
      final bytes = BytesBuilder(copy: false);
      final timer = Stopwatch()..start();
      await for (final chunk in response.stream.timeout(timeout)) {
        if (chunk.length > 65536 - bytes.length || timer.elapsed > timeout) {
          throw const SdkExchangeFailure('response_limit');
        }
        bytes.add(chunk);
      }
      return codec.decodeResponse(
        httpStatus: response.statusCode,
        body: bytes.takeBytes(),
      );
    } on SdkExchangeFailure {
      rethrow;
    } on SdiTokenFailure {
      rethrow;
    } on SdiPayloadFailure {
      rethrow;
    } on Object {
      throw const SdkExchangeFailure('transport_or_response');
    }
  }
}

class SdkExchangeFailure implements Exception {
  const SdkExchangeFailure(this.stage, {this.httpStatus});
  final String stage;
  final int? httpStatus;
  @override
  String toString() =>
      'SdkExchangeFailure($stage${httpStatus == null ? '' : ', HTTP $httpStatus'})';
}
