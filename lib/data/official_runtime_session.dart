import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'hongguo_client.dart' show object, text, integer, signRequest;
import 'request_signer.dart';
import 'runtime_playback_provider.dart';
import 'visitor_identity.dart';

/// These stage codes deliberately contain no URL queries, identity or body data.
class RuntimePlaybackFailure implements Exception {
  const RuntimePlaybackFailure(this.stage, this.reason);
  final String stage, reason;
  @override
  String toString() => '来源流程失败（$stage/$reason）';
}

/// Own registration cookies only; no account cookies or third-party cookie jar.
class RegistrationSessionClient extends http.BaseClient {
  RegistrationSessionClient(this.inner);
  final http.Client inner;
  final Map<String, String> _cookies = {};
  String get playbackCookie =>
      _cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final registration =
        request.url.path == '/service/2/device_register/' &&
        {
          'log5-applog.fqnovel.com',
          'log5-applog-lf.fqnovel.com',
        }.contains(request.url.host);
    if (registration) _cookies.clear();
    final response = await inner.send(request);
    if (registration && response.statusCode == 200) {
      for (final m in RegExp(
        r'(?:^|,\s*)(install_id|ttreq|store-region|store-region-src)=([^;,\r\n]+)',
      ).allMatches(response.headers['set-cookie'] ?? '')) {
        if (m[2]!.length <= 2048) _cookies[m[1]!] = m[2]!;
      }
    }
    return response;
  }

  @override
  void close() => inner.close();
}

/// Opt-in reconstruction of the observed settings -> AB -> model flow.
/// Not a replacement for the official native security SDK. No automatic retry
/// with new visitors on ambiguous empty model responses.
class OfficialRuntimeSession implements RuntimePlaybackProvider {
  OfficialRuntimeSession({
    required this.identities,
    required this.signer,
    required this.client,
    this.cacheFile,
    this.onStage,
    DateTime Function()? now,
    this.appHost = 'api5-normal-sinfonlinec.fqnovel.com',
  }) : now = now ?? DateTime.now {
    if (!{
      'api5-normal-sinfonlineb.fqnovel.com',
      'api5-normal-sinfonlinec.fqnovel.com',
    }.contains(appHost)) {
      throw ArgumentError('Unsupported source host');
    }
  }
  final VisitorIdentityProvider identities;
  final RuntimeRequestSigner signer;
  final RegistrationSessionClient client;
  final File? cacheFile;
  final void Function(String stage, String result)? onStage;
  final DateTime Function() now;
  final String appHost;
  // Local request budget, not a claim about the official SDK's interval.
  static const refreshInterval = Duration(minutes: 10);
  static const maxResponseBytes = 2 * 1024 * 1024;
  static const routeKey = 'video_player_api_dr_scene';
  static const expiryKey = 'video_feed_video_model_expire_strategy_699';
  static const supportedKeys = {routeKey, expiryKey};
  static const profile = <String, String>{
    'aid': '8662',
    'app_name': 'novelread',
    'channel': 'update_64',
    'version_code': '73932',
    'version_name': '7.3.9.32',
    'manifest_version_code': '73932',
    'update_version_code': '73932',
    'pv_player': '73932',
    'device_platform': 'android',
    'os': 'android',
    'device_type': '25053RT47C',
    'device_brand': 'Redmi',
    'os_api': '36',
    'os_version': '16',
    'resolution': '1280*2772',
    'dpi': '520',
    'language': 'zh',
    'ac': 'wifi',
    'ssmix': 'a',
  };
  final Map<String, dynamic> _settings = {};
  String _owner = '', _context = '';
  int _settingsTime = 0;
  DateTime? _updated;
  Future<void> _tail = Future.value();
  bool get sceneRouting => object(_settings[routeKey])['enable'] == true;
  int get settingsTime => _settingsTime;

  Map<String, dynamic> _config(dynamic value) {
    if (value is String && value.length <= 16384) {
      try {
        value = jsonDecode(value);
      } catch (_) {
        return {};
      }
    }
    final raw = object(value);
    return {
      if (raw['enable'] is bool) 'enable': raw['enable'],
      if (raw['enable_extend_expire_time'] is bool)
        'enable_extend_expire_time': raw['enable_extend_expire_time'],
      if (raw['advance_request_time'] is num)
        'advance_request_time': raw['advance_request_time'],
    };
  }

  Future<void> _load(RegisteredVisitor visitor) async {
    final owner = sha256
        .convert(utf8.encode('${visitor.deviceId}:${visitor.installId}'))
        .toString();
    if (owner == _owner) return;
    _owner = owner;
    _context = '';
    _settingsTime = 0;
    _settings.clear();
    _updated = null;
    final file = cacheFile;
    if (file == null) return;
    try {
      if (!await file.exists() || await file.length() > 65536) return;
      final j = object(jsonDecode(await file.readAsString()));
      if (j['version'] != 1 || j['owner'] != owner) return;
      final updated = DateTime.tryParse(text(j['updated']));
      if (updated == null || updated.isAfter(now())) return;
      _context = text(j['context']);
      if (_context.length > 16384) _context = '';
      _settingsTime = integer(j['settingsTime']);
      for (final e in object(j['settings']).entries) {
        if (supportedKeys.contains(e.key)) _settings[e.key] = _config(e.value);
      }
      // A previous process must validate with the server before using the cache.
    } catch (_) {
      /* Treat damaged or missing caches as a new session. */
    }
  }

  Future<Map<String, dynamic>> _post(
    String stage,
    String host,
    String path,
    String body,
    RegisteredVisitor visitor, [
    Map<String, String> extra = const {},
  ]) async {
    final instant = now();
    final uri = Uri.https(
      host,
      path,
      SplayTreeMap<String, String>.from({
        ...profile,
        ...visitor.parameters,
        ...extra,
        'ts': '${instant.millisecondsSinceEpoch ~/ 1000}',
        '_rticket': '${instant.millisecondsSinceEpoch}',
      }),
    );
    try {
      final signed = await signer
          .signRuntime(uri, body, visitor.parameters)
          .timeout(const Duration(seconds: 15));
      if (signed.url != uri || signed.body != body || signed.method != 'POST') {
        throw RuntimePlaybackFailure(stage, 'invalid_signed_request');
      }
      final abort = Completer<void>();
      final timer = Timer(const Duration(seconds: 25), () => abort.complete());
      try {
        final req = http.AbortableRequest('POST', uri, abortTrigger: abort.future)
          ..followRedirects = false
          ..headers.addAll({
            'User-Agent':
                'com.phoenix.read/73932 (Linux; U; Android 16; zh_CN; 25053RT47C)',
            'Accept': 'application/json',
            'Content-Type': 'application/json; charset=utf-8',
            'sdk-version': '2',
            'x-xs-from-web': '0',
            'x-ss-dp': '8662',
            ...signRequest(uri.query, body, instant),
            ...signed.headers,
            if (host == appHost && client.playbackCookie.isNotEmpty)
              'Cookie': client.playbackCookie,
          })
          ..bodyBytes = utf8.encode(body);
        final response = await client.send(req);
        if (response.statusCode != 200) {
          throw RuntimePlaybackFailure(stage, 'http_${response.statusCode}');
        }
        final bytes = <int>[];
        await for (final chunk in response.stream) {
          if (bytes.length + chunk.length > maxResponseBytes) {
            throw RuntimePlaybackFailure(stage, 'response_too_large');
          }
          bytes.addAll(chunk);
        }
        if (bytes.isEmpty) {
          throw RuntimePlaybackFailure(stage, 'empty_response');
        }
        final decoded = jsonDecode(utf8.decode(bytes));
        if (decoded is! Map) {
          throw RuntimePlaybackFailure(stage, 'invalid_json');
        }
        onStage?.call(stage, 'http_200_${bytes.length}_bytes');
        return object(decoded);
      } finally {
        timer.cancel();
        if (!abort.isCompleted) abort.complete();
      }
    } on RuntimePlaybackFailure {
      rethrow;
    } catch (_) {
      throw RuntimePlaybackFailure(stage, 'transport_or_parse');
    }
  }

  Future<void> _sync(RegisteredVisitor visitor) async {
    if (_updated != null) {
      final age = now().difference(_updated!);
      if (!age.isNegative && age < refreshInterval) return;
    }
    final result = await _post(
      'settings',
      'is.snssdk.com',
      '/service/settings/v3/',
      '\u0000',
      visitor,
      {
        'app': '1',
        'settings_time': '$_settingsTime',
        'account_region': 'CN',
        if (_context.isNotEmpty) 'ctx_infos': _context,
      },
    );
    final data = object(result['data']);
    if (result['message'] != 'success' ||
        data['settings'] is! Map ||
        data['settings_time'] is! int ||
        integer(data['settings_time']) < _settingsTime) {
      throw const RuntimePlaybackFailure('settings', 'invalid_or_stale');
    }
    final settings = object(data['settings']);
    final next = Map<String, dynamic>.from(_settings);
    for (final e in settings.entries) {
      if (supportedKeys.contains(e.key)) next[e.key] = _config(e.value);
    }
    for (final key
        in settings['__null'] is List ? settings['__null'] : const []) {
      next.remove(key);
    }
    // Request just the known playback switches, never the whole user profile.
    final ab = await _post(
      'ab_config',
      appHost,
      '/reading/ugc/ab/config/v',
      jsonEncode({'ab_keys': supportedKeys.toList()}),
      visitor,
    );
    if (ab['code'] != 0 || object(ab['data'])['ab_result'] is! Map) {
      throw const RuntimePlaybackFailure('ab_config', 'invalid_response');
    }
    for (final e in object(object(ab['data'])['ab_result']).entries) {
      if (supportedKeys.contains(e.key)) next[e.key] = _config(e.value);
    }
    _settings
      ..clear()
      ..addAll(next);
    _settingsTime = integer(data['settings_time']);
    final context = text(data['ctx_infos']);
    if (context.length <= 16384) _context = context;
    _updated = now();
    onStage?.call('route', sceneRouting ? 'scene_enabled' : 'batch_default');
    final file = cacheFile;
    if (file != null) {
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(
        jsonEncode({
          'version': 1,
          'owner': _owner,
          'updated': _updated!.toUtc().toIso8601String(),
          'context': _context,
          'settingsTime': _settingsTime,
          'settings': _settings,
        }),
        flush: true,
      );
      await temp.rename(file.path);
    }
  }

  @override
  Future<Map<String, dynamic>> fetchModel(String episodeId) {
    if (!RegExp(r'^\d{1,32}$').hasMatch(episodeId)) {
      return Future.error(ArgumentError('Invalid episode'));
    }
    final result = _tail.then((_) async {
      final visitor = await identities.get();
      onStage?.call('identity', 'ready');
      await _load(visitor);
      await _sync(visitor);
      final path = sceneRouting
          ? '/novel/player/multi_video_model/player/v1/'
          : '/novel/player/multi_video_model/v1/';
      final model = await _post(
        'model',
        appHost,
        path,
        jsonEncode({
          if (sceneRouting) 'dr_scene': 'player',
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
          'mixed_video_id_map': {
            '1004': [episodeId],
          },
        }),
        visitor,
      );
      if (model['code'] != 0 && model['Code'] != 0) {
        throw const RuntimePlaybackFailure('model', 'business_error');
      }
      return model;
    });
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }
}
