// SPDX-License-Identifier: GPL-3.0-only
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;

import '../runtime_playback_provider.dart';
import 'installation.dart';
import 'signing.dart';

abstract interface class V5RequestSecurity {
  /// Must initialize/revalidate the caller's own SDK session before signing.
  Future<void> prepare(V5Installation installation);

  /// Signs locally after preparation, without a lengthy initialization exchange.
  Future<Map<String, String>> sign(
    V5RequestInput input,
    V5Installation installation,
  );
}

class V5SourceFailure implements Exception {
  const V5SourceFailure(this.stage, this.reason);
  final String stage, reason;
  @override
  String toString() => '来源请求失败（$stage/$reason）';
}

/// Sends the same compressed bytes that were given to every signing primitive.
/// No automatic identity replacement follows an ambiguous empty model response.
final class V5ModelSource implements RuntimePlaybackProvider {
  V5ModelSource({
    required this.client,
    required this.installations,
    required this.security,
    required Map<String, String> profile,
    required this.userAgent,
    this.host = 'api5-normal-sinfonlineb.fqnovel.com',
    DateTime Function()? now,
  }) : profile = Map.unmodifiable(profile),
       now = now ?? DateTime.now {
    if (!{
      'api5-normal-sinfonlinea.fqnovel.com',
      'api5-normal-sinfonlineb.fqnovel.com',
      'api5-normal-sinfonlinec.fqnovel.com',
    }.contains(host)) {
      throw ArgumentError('Unsupported model host');
    }
    if (profile['aid'] != '8662' ||
        profile.containsKey('device_id') ||
        profile.containsKey('iid') ||
        profile.containsKey('cdid') ||
        profile.containsKey('klink_egdi')) {
      throw ArgumentError('Profile must not contain installation identifiers');
    }
  }
  final http.Client client;
  final V5InstallationStore installations;
  final V5RequestSecurity security;
  final Map<String, String> profile;
  final String userAgent, host;
  final DateTime Function() now;
  final Random _requestRandom = Random.secure();

  @override
  Future<Map<String, dynamic>> fetchModel(String episodeId) async {
    if (!RegExp(r'^[1-9]\d{10,24}$').hasMatch(episodeId)) {
      throw ArgumentError('Invalid episode identifier');
    }
    final installation = await installations.get();
    await security.prepare(installation);
    final ticket = now().millisecondsSinceEpoch;
    final uri = Uri.https(host, '/novel/player/multi_video_model/player/v1', {
      ...profile,
      ...installation.parameters,
      '_rticket': '$ticket',
    });
    final body = gzip.encode(
      utf8.encode(
        jsonEncode({
          'biz_param': {
            'detail_page_version': 0,
            'device_level': 3,
            'disable_digg_stat': false,
            'disable_video_relate_book': false,
            'need_all_video_definition': true,
            'need_mp4_align': false,
            'use_os_player': false,
            'use_server_dns': false,
            'video_platform': 1024,
          },
          'dr_scene': 'player',
          'mixed_video_id_map': {
            '1004': [episodeId],
          },
        }),
      ),
    );
    // The gzip timestamp is stable within this one request; no body is rebuilt
    // after hashing/signing. Every signature receives exactly these wire bytes.
    final input = V5RequestInput(
      url: uri.toString(),
      khronos: ticket ~/ 1000,
      body: body,
    );
    final signatures = await security.sign(input, installation);
    const requiredHeaders = {
      'x-argus',
      'x-gorgon',
      'x-helios',
      'x-khronos',
      'x-ladon',
      'x-medusa',
    };
    if (!requiredHeaders.every(
          (name) => signatures[name]?.isNotEmpty == true,
        ) ||
        signatures['x-khronos'] != '${input.khronos}' ||
        signatures.keys.any(
          (k) => !requiredHeaders.contains(k) && k != 'x-tt-dt',
        )) {
      throw const V5SourceFailure('signing', 'incomplete_headers');
    }
    final request = http.Request('POST', uri)
      ..followRedirects = false
      ..bodyBytes = body;
    request.headers.addAll({
      'accept': 'application/json; charset=utf-8,application/x-protobuf',
      'content-type': 'application/json; charset=UTF-8',
      'content-encoding': 'gzip',
      'user-agent': userAgent,
      'lc': '101',
      'passport-sdk-version': '5051452',
      'sdk-version': '2',
      'x-ss-req-ticket': '$ticket',
      'x-reading-request': '$ticket-${_requestRandom.nextInt(1 << 31)}',
      'x-ss-stub': input.bodyStub!,
      'x-vc-bdturing-sdk-version': '4.0.3.cn',
      'x-xs-from-web': '0',
      'x-tt-store-region': ?installation.cookies['store-region'],
      'x-tt-store-region-src': ?installation.cookies['store-region-src'],
      if (installation.cookies.isNotEmpty) 'cookie': installation.cookieHeader,
      ...signatures,
    });
    try {
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 25));
      if (response.statusCode != 200) {
        await response.stream.listen(null).cancel();
        throw V5SourceFailure('model', 'http_${response.statusCode}');
      }
      await installations.acceptSourceCookies(response.headers['set-cookie']);
      final bytes = <int>[];
      final elapsed = Stopwatch()..start();
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 25),
      )) {
        bytes.addAll(chunk);
        if (bytes.length > 2 * 1024 * 1024 ||
            elapsed.elapsed > const Duration(seconds: 25)) {
          throw const V5SourceFailure('model', 'response_limit');
        }
      }
      if (bytes.isEmpty) throw const V5SourceFailure('model', 'empty_response');
      final model = jsonDecode(utf8.decode(bytes));
      if (model is! Map<String, dynamic> ||
          (model['code'] != 0 && model['Code'] != 0)) {
        throw const V5SourceFailure('model', 'business_response');
      }
      return model;
    } on V5SourceFailure {
      rethrow;
    } catch (_) {
      throw const V5SourceFailure('model', 'transport_or_parse');
    }
  }
}
