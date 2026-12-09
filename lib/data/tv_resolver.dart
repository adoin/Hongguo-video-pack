import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../domain/drama.dart';
import '../services/app_logs.dart';
import '../services/app_storage.dart';
import 'visitor_identity.dart';

const _playbackHost = 'api5-normal-sinfonlineb.fqnovel.com';
const _playbackHostAlternate = 'api5-normal-sinfonlinea.fqnovel.com';
const _registerHost = 'log5-applog-lf.fqnovel.com';
const _detailPath = '/novel/player/multi_video_detail/preload/v1';
const _playerPath = '/novel/player/multi_video_model/player/v1';
const _playerUa =
    'com.phoenix.read/73932 (Linux; U; Android 12; zh_CN_#Hans; PGT-AN10; Build/V417IR;tt-ok/3.12.13.20)';
const _detailUa =
    'com.phoenix.read/73532 (Linux; U; Android 16; zh_CN; 25053RT47C; Build/BP2A.250605.031.A3; Cronet/TTNetVersion:04657795 2026-01-23 QuicVersion:c67e9834 2025-09-08)';
const _registerUa =
    'com.phoenix.read/72232 (Linux; U; Android 16; zh_CN; 25053RT47C; Build/BP2A.250605.031.A3)';

const _signerAssets = [
  'passport-shim.js',
  'playback-v5-carrier.js',
  'playback-v5-constants.json',
  'playback-v5-sign.js',
  'tv_worker.cjs',
];

/// Anonymous catalog and playback resolution.
///
/// Episode lists use the signed preload detail route. Playable addresses use
/// the gzip player route with the v5 envelope. Both were checked against the
/// current upstream; the older video-tab GET is kept only as a signer mode.
class TvResolver {
  TvResolver({http.Client? client, this.directory, this.workerDirectory})
    : _http = client ?? http.Client(),
      _ownsClient = client == null;

  final http.Client _http;
  final bool _ownsClient;
  final Future<Directory> Function()? directory;
  final String? workerDirectory;
  _PlaybackIdentity? _identity;
  Future<String>? _worker;

  void close() {
    if (_ownsClient) _http.close();
  }

  Future<Drama> fetchDrama(String seriesId) async {
    if (!RegExp(r'^[1-9]\d{0,31}$').hasMatch(seriesId)) {
      throw const FormatException('剧集 ID 无效');
    }
    Object? last;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final stamp = DateTime.now().millisecondsSinceEpoch;
        final body = utf8.encode(
          jsonEncode({
            'dr_scene': 'preload',
            'series_id': seriesId,
            'biz_param': {
              'detail_page_version': 0,
              'disable_digg_stat': false,
              'disable_video_relate_book': false,
              'need_all_video_definition': false,
              'need_mp4_align': false,
              'source': 7,
              'use_os_player': false,
              'use_server_dns': false,
            },
          }),
        );
        final device = _oneShotDevice();
        final values = _detailQuery(device);
        final signed = await _sign(
          mode: 'keys',
          values: values,
          body: body,
          stamp: stamp,
          keys: [...values.keys.toList()..sort(), '_rticket'],
        );
        final response =
            await _send('POST', _playbackHost, _detailPath, signed, body, {
              'User-Agent': _detailUa,
              'Accept': 'application/json',
              'Content-Type': 'application/json; charset=utf-8',
              'X-XS-From-Web': '0',
              'Sdk-Version': '2',
              'X-SS-DP': '8662',
            });
        return parsePreloadDrama(
          jsonDecode(utf8.decode(response)) as Map,
          seriesId,
        );
      } catch (error) {
        last = error;
      }
    }
    throw StateError('分集目录暂不可用：$last');
  }

  Future<Map<String, dynamic>> fetchModel(String episodeId) async {
    if (!RegExp(r'^[1-9]\d{0,31}$').hasMatch(episodeId)) {
      throw const FormatException('分集 ID 无效');
    }
    final identity = await _identityForPlayback();
    final payload = utf8.encode(
      jsonEncode({
        'biz_param': {
          'detail_page_version': 0,
          'device_level': 1,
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
        'dr_scene': 'player',
      }),
    );
    final body = gzip.encode(payload);
    Object? last;
    for (final host in [_playbackHost, _playbackHostAlternate]) {
      try {
        final stamp = DateTime.now().millisecondsSinceEpoch;
        final signed = await _sign(
          mode: 'sign',
          values: {
            'aid': '8662',
            'app_name': 'novelread',
            'version_code': '74332',
            'version_name': '7.4.3.32',
            'manifest_version_code': '74332',
            'channel': 'vivo_8662_64',
            'device_platform': 'android',
            'device_type': 'PGT-AN10',
            'os_version': '12',
            'update_version_code': '74332',
            'iid': identity.installId,
            'cdid': identity.cdid,
            'device_id': identity.deviceId,
          },
          body: body,
          stamp: stamp,
        );
        final response = await _send('POST', host, _playerPath, signed, body, {
          'User-Agent': _playerUa,
          'Accept': 'application/json',
          'Content-Type': 'application/json; charset=utf-8',
          'Content-Encoding': 'gzip',
        });
        final root = jsonDecode(utf8.decode(response)) as Map;
        if ('${root['code'] ?? 0}' != '0') {
          throw StateError('播放模型业务码 ${root['code']}');
        }
        final data = root['data'];
        if (data is! Map) throw StateError('播放模型缺少数据');
        final direct = data[episodeId];
        final nested = data['1004'];
        final entry = direct is Map
            ? direct
            : nested is Map
            ? nested[episodeId]
            : null;
        if (entry is! Map || entry['video_model'] == null) {
          throw StateError('播放模型未包含该集');
        }
        var model = entry['video_model'];
        if (model is String) model = jsonDecode(model);
        if (model is! Map) throw StateError('播放模型格式无效');
        return Map<String, dynamic>.from(model);
      } catch (error) {
        last = error;
        AppLogs.shared.add(LogLevel.warning, '取流', '播放模型请求未完成，准备重试。');
      }
    }
    throw StateError('播放地址暂不可用：$last');
  }

  Future<_PlaybackIdentity> _identityForPlayback() async {
    final cached = _identity;
    if (cached != null) return cached;
    final file = await _identityFile();
    if (file != null && await file.exists()) {
      try {
        final saved = jsonDecode(await file.readAsString());
        if (saved is Map && saved['version'] == 1) {
          return _identity = _PlaybackIdentity(
            saved['device_id'] as String,
            saved['install_id'] as String,
            saved['cdid'] as String,
          );
        }
      } catch (_) {
        /* Register again when the local file is unreadable. */
      }
    }
    final created = await _register();
    if (file != null) {
      await file.parent.create(recursive: true);
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsString(
        jsonEncode({
          'version': 1,
          'device_id': created.deviceId,
          'install_id': created.installId,
          'cdid': created.cdid,
        }),
        flush: true,
      );
      await temporary.rename(file.path);
    }
    return _identity = created;
  }

  Future<File?> _identityFile() async {
    final resolver = directory;
    if (resolver == null) {
      try {
        final root = await appSupportDirectory();
        return File(p.join(root.path, 'data', 'tv-visitor-v1.json'));
      } catch (_) {
        return null;
      }
    }
    final dir = await resolver();
    return File(p.join(dir.path, 'tv-visitor-v1.json'));
  }

  Future<_PlaybackIdentity> _register() async {
    final random = Random.secure();
    String hex(int count) => List.generate(
      count,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    String uuid() {
      final bytes = List<int>.generate(16, (_) => random.nextInt(256));
      bytes[6] = (bytes[6] & 0x0f) | 0x40;
      bytes[8] = (bytes[8] & 0x3f) | 0x80;
      final h = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
          '${h.substring(16, 20)}-${h.substring(20)}';
    }

    final cdid = uuid();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final plain = utf8.encode(
      jsonEncode({
        'magic_tag': 'ss_app_log',
        'header': {
          'display_name': '红果免费短剧',
          'update_version_code': 73932,
          'manifest_version_code': 73932,
          'app_version_minor': '7.3.9.32',
          'aid': 8662,
          'channel': 'update_64',
          'package': 'com.phoenix.read',
          'app_version': '7.3.9.32',
          'version_code': 73932,
          'sdk_version': '3.7.0-rc.34-fanqie-xiaoshuo',
          'sdk_target_version': 29,
          'git_hash': '3a88f4e',
          'os': 'Android',
          'os_version': '16',
          'os_api': 36,
          'device_model': '25053RT47C',
          'device_brand': 'Redmi',
          'device_manufacturer': 'Redmi',
          'cpu_abi': 'arm64-v8a',
          'release_build': 'b5e187f',
          'density_dpi': 520,
          'display_density': 'mdpi',
          'resolution': '1280x2772',
          'language': 'zh',
          'timezone': 8,
          'access': 'wifi',
          'not_request_sender': 0,
          'carrier': 'CHINA MOBILE',
          'mcc_mnc': '46000',
          'rom': 'eng.root.20231116.160340',
          'rom_version': 'W528JS release-keys',
          'cdid': cdid,
          'sig_hash': '56a962410c494bbaf0b58dba20cae56f',
          'openudid': hex(8),
          'clientudid': uuid(),
          'ipv6_list': <String>[],
          'region': 'CN',
          'tz_name': 'Asia/Shanghai',
          'tz_offset': 28800,
          'sim_region': 'cn',
          'sim_serial_number': <String>[],
          'oaid_may_support': false,
          'req_id': uuid(),
          'device_platform': 'android',
          'custom': {
            'account_region_src': 'fallback',
            'account_region': 'cn',
            'host_bit': 64,
            'dragon_device_type': 'phone',
          },
          'pre_installed_channel': '',
          'apk_first_install_time': stamp,
          'is_system_app': 0,
          'sdk_flavor': 'china',
          'guest_mode': 0,
        },
        '_gen_time': stamp,
      }),
    );
    final body = encodeVisitorRegistration(plain);
    final response = await _http
        .post(
          Uri.https(_registerHost, '/service/2/device_register/', {
            'tt_data': 'a',
            'cronet_version': '8d40f833_2026-03-03',
            'ttnet_version': '4.2.243.31-douyin',
            'use_store_region_cookie': '1',
          }),
          headers: {
            'User-Agent': _registerUa,
            'Accept': 'application/json',
            'Content-Type': 'application/octet-stream;tt-data=a',
            'log-encode-type': 'gzip',
            'x-ss-dp': '8662',
            'x-ss-req-ticket': '$stamp',
            'x-vc-bdturing-sdk-version': '4.0.3.cn',
            'lc': '101',
            'sdk-version': '2',
            'passport-sdk-version': '5051452',
            'x-neptune': '-8|50:51:59:30:40:47:49:39',
            'x-ss-stub': md5.convert(body).toString().toUpperCase(),
          },
          body: body,
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
      throw StateError('设备注册失败（HTTP ${response.statusCode}）');
    }
    final root = jsonDecode(utf8.decode(response.bodyBytes));
    if (root is! Map) throw StateError('设备注册响应无效');
    final deviceId = '${root['device_id_str'] ?? root['device_id'] ?? ''}';
    final installId = '${root['install_id_str'] ?? root['install_id'] ?? ''}';
    if (!RegExp(r'^[1-9]\d{5,}$').hasMatch(deviceId) ||
        !RegExp(r'^[1-9]\d{5,}$').hasMatch(installId)) {
      throw StateError('设备注册未返回有效身份');
    }
    return _PlaybackIdentity(deviceId, installId, cdid);
  }

  Map<String, String> _detailQuery(_OneShotDevice device) => {
    'ac': 'wifi',
    'aid': '8662',
    'app_name': 'novelread',
    'channel': 'update_64',
    'device_brand': 'Redmi',
    'device_id': device.deviceId,
    'device_platform': 'android',
    'device_type': '25053RT47C',
    'dpi': '520',
    'iid': device.installId,
    'language': 'zh',
    'manifest_version_code': '73532',
    'os': 'android',
    'os_api': '36',
    'os_version': '16',
    'resolution': '1280*2772',
    'ssmix': 'a',
    'update_version_code': '73532',
    'version_code': '73532',
    'version_name': '7.3.5.32',
  };

  _OneShotDevice _oneShotDevice() {
    final random = Random.secure();
    String id() {
      final text = List.generate(16, (_) => '${random.nextInt(10)}').join();
      return '1${text.substring(1)}';
    }

    return _OneShotDevice(id(), id());
  }

  Future<List<int>> _send(
    String method,
    String host,
    String path,
    _Signed signed,
    List<int> body,
    Map<String, String> headers,
  ) async {
    final uri = Uri.parse('https://$host$path?${signed.query}');
    final response =
        await (method == 'GET'
                ? _http.get(uri, headers: {...headers, ...signed.headers})
                : _http.post(
                    uri,
                    headers: {...headers, ...signed.headers},
                    body: body,
                  ))
            .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
      throw StateError('$path HTTP ${response.statusCode} 空响应');
    }
    return response.bodyBytes;
  }

  Future<_Signed> _sign({
    required String mode,
    required Map<String, String> values,
    required List<int> body,
    required int stamp,
    List<String>? keys,
  }) async {
    final worker = await (_worker ??= _prepareWorker());
    final node = await _nodeExecutable();
    final process = await Process.start(node, [worker]);
    final output = process.stdout.transform(utf8.decoder).join();
    final errors = process.stderr.transform(utf8.decoder).join();
    process.stdin.add(
      utf8.encode(
        jsonEncode({
          'mode': mode,
          'values': values,
          'body': base64Encode(body),
          'stamp': stamp,
          'keys': ?keys,
        }),
      ),
    );
    await process.stdin.close();
    final exit = await process.exitCode.timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        process.kill();
        return -1;
      },
    );
    final text = await output;
    final errorText = await errors;
    if (exit != 0 || text.isEmpty) {
      AppLogs.shared.add(
        LogLevel.error,
        '签名',
        errorText.isEmpty ? '播放签名进程退出 $exit' : '播放签名进程失败',
      );
      throw StateError('播放签名失败');
    }
    final decoded = jsonDecode(text);
    if (decoded is! Map ||
        decoded['query'] is! String ||
        decoded['headers'] is! Map) {
      throw StateError('播放签名结果无效');
    }
    return _Signed(
      decoded['query'] as String,
      Map<String, String>.from(decoded['headers'] as Map),
    );
  }

  Future<String> _nodeExecutable() async {
    final bundled = p.join(
      p.dirname(Platform.resolvedExecutable),
      'runtime',
      Platform.isWindows ? 'node.exe' : 'node',
    );
    if (await File(bundled).exists()) return bundled;
    return Platform.isWindows ? 'node.exe' : 'node';
  }

  Future<String> _prepareWorker() async {
    final override = workerDirectory;
    if (override != null) return p.join(override, 'tv_worker.cjs');
    final dev = Directory('assets/protocol/v5');
    if (await File(p.join(dev.path, 'tv_worker.cjs')).exists()) {
      return p.join(dev.path, 'tv_worker.cjs');
    }
    final root = await appSupportDirectory();
    final dir = await Directory(
      p.join(root.path, 'protocol-v5'),
    ).create(recursive: true);
    for (final name in _signerAssets) {
      final data = await rootBundle.loadString('assets/protocol/v5/$name');
      await File(p.join(dir.path, name)).writeAsString(data, flush: true);
    }
    return p.join(dir.path, 'tv_worker.cjs');
  }
}

class _PlaybackIdentity {
  const _PlaybackIdentity(this.deviceId, this.installId, this.cdid);
  final String deviceId, installId, cdid;
}

class _OneShotDevice {
  const _OneShotDevice(this.deviceId, this.installId);
  final String deviceId, installId;
}

class _Signed {
  const _Signed(this.query, this.headers);
  final String query;
  final Map<String, String> headers;
}

/// Parses the preload detail envelope into a complete, ordered episode list.
Drama parsePreloadDrama(Map<dynamic, dynamic> payload, String seriesId) {
  if ('${payload['code'] ?? ''}' != '0') {
    throw const FormatException('分集目录业务码无效');
  }
  final data = payload['data'];
  if (data is! Map) throw const FormatException('分集目录缺少数据');
  final entry = data[seriesId];
  if (entry is! Map) throw const FormatException('分集目录未包含该剧');
  if (entry['has_more'] == true || entry['has_more'] == 1) {
    throw const FormatException('分集目录不完整');
  }
  final video = entry['video_data'];
  if (video is! Map) throw const FormatException('分集目录缺少剧集信息');
  if ('${video['content_type'] ?? ''}' == '1003') {
    throw const FormatException('当前目录不是短剧分集');
  }
  final series = '${video['series_id_str'] ?? video['series_id'] ?? ''}';
  if (series != seriesId) throw const FormatException('分集目录与请求剧集不一致');
  for (final key in ['series_id', 'series_id_str']) {
    if (video[key] != null && '${video[key]}' != seriesId) {
      throw const FormatException('分集目录身份不一致');
    }
  }
  if (video['has_more'] == true || video['has_more'] == 1) {
    throw const FormatException('分集目录不完整');
  }
  final rows = video['video_list'];
  if (rows is! List || rows.isEmpty || rows.length > 10000) {
    throw const FormatException('分集列表无效');
  }
  final declared = int.tryParse('${video['episode_cnt'] ?? ''}');
  if (declared != null && declared != rows.length) {
    throw const FormatException('分集数量与目录不一致');
  }
  final episodes = <Episode>[];
  final seen = <String>{};
  for (var i = 0; i < rows.length; i++) {
    final row = rows[i];
    if (row is! Map) throw const FormatException('分集记录无效');
    for (final key in ['series_id', 'series_id_str']) {
      if (row[key] != null && '${row[key]}' != seriesId) {
        throw const FormatException('分集属于其他剧集');
      }
    }
    final id = '${row['vid'] ?? ''}';
    if (!RegExp(r'^[1-9]\d{0,31}$').hasMatch(id) || !seen.add(id)) {
      throw const FormatException('分集 ID 无效或重复');
    }
    final index = int.tryParse('${row['vid_index'] ?? ''}');
    if (index != null && index != i + 1) {
      throw const FormatException('分集编号不连续');
    }
    episodes.add(Episode(id, i + 1));
  }
  return Drama(
    id: seriesId,
    title: '${video['series_title'] ?? video['series_name'] ?? ''}',
    cover: '${video['series_cover'] ?? ''}',
    intro: '${video['series_intro'] ?? ''}',
    source: '预加载分集目录',
    episodes: episodes,
  );
}
