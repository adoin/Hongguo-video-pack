import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../domain/drama.dart';
import 'api_package.dart';
import 'tt_encrypt.dart';
import 'v5_playback_signer.dart';

/// Sanitized steps for a catalog or playback attempt. No identities, URLs, or keys.
class ResolveTrace {
  final steps = <String>[];

  void add(String line) {
    final clean = line
        .replaceAll(RegExp(r'https?://\S+'), '[链接]')
        .replaceAll(RegExp(r'\b\d{16,}\b'), '[标识]')
        .replaceAll(RegExp(r'\b[a-fA-F0-9]{32,}\b'), '[密钥]');
    if (steps.length < 16) steps.add(clean);
  }

  String get text => steps.join('\n');
}

const catalogHosts = [
  'api5-normal-sinfonlineb.fqnovel.com',
  'api5-normal-sinfonlinea.fqnovel.com',
  'api5-normal-lf.fqnovel.com',
  'api5-normal-hl.fqnovel.com',
];

const _detailPath = '/novel/player/multi_video_detail/preload/v1';
const _directoryPlayerPath = '/novel/player/multi_video_detail/player/v1';
const _playerPath = '/novel/player/multi_video_model/player/v1';
const _myDouyinUa =
    'com.phoenix.read/74332 (Linux; U; Android 14; zh_CN; 23127PN0CC; Build/UKQ1.230804.001; Cronet/TTNetVersion:8d40f833 2026-03-03 QuicVersion:21ac1950 2025-11-18)';
const _directoryUa =
    'com.phoenix.read/73932 (Linux; U; Android 14; zh_CN; 23127PN0CC; Build/UKQ1.230804.001; Cronet/TTNetVersion:8d40f833 2026-03-03 QuicVersion:21ac1950 2025-11-18)';

typedef CatalogIdentity = ({
  String deviceId,
  String installId,
  String cdid,
  String openudid,
  String source,
});
const _registerHosts = [
  'log5-applog-lf.fqnovel.com',
  'log5-applog.fqnovel.com',
];

/// Shared catalog/playback requests used by the app and the Windows probe.
class CatalogSession {
  CatalogSession({
    required http.Client http,
    required this.signer,
    ResolveTrace? trace,
  }) : client = http,
       trace = trace ?? ResolveTrace();

  final http.Client client;
  final V5PlaybackSigner signer;
  final ResolveTrace trace;

  Future<Drama> fetchDrama(
    String seriesId, {
    Future<CatalogIdentity> Function()? registered,
    DirectorySource? source,
  }) async {
    if (!RegExp(r'^[1-9]\d{0,31}$').hasMatch(seriesId)) {
      throw const FormatException('剧集 ID 无效');
    }
    trace.add('签名常量=${signer.source}');
    if (source == null || source == DirectorySource.preload) {
      trace.add('目录路径=v5预加载；一次性身份；不读取旧版 visitor 文件');
      final drama = await _preloadDirectory(seriesId);
      if (drama != null) return drama;
    }
    if (registered != null && (source == null || source == DirectorySource.player)) {
      trace.add('使用本机注册身份读取 player 目录');
      try {
        final identity = await registered();
        trace.add('设备注册结果=${identity.source}');
        final drama = await _playerDirectory(seriesId, identity);
        if (drama != null) return drama;
      } catch (error) {
        trace.add('player 目录读取失败：${_safeError(error)}');
      }
    }
    throw StateError(trace.text);
  }

  Future<Drama?> _preloadDirectory(String seriesId) async {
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
    for (final host in catalogHosts) {
      final drama = await _preload(host, seriesId, body, _oneShotQuery());
      if (drama != null) return drama;
    }
    return null;
  }

  Future<Map<String, dynamic>> fetchModel(
    String episodeId, {
    required String deviceId,
    required String installId,
    required String cdid,
  }) async {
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
    final gzipBody = gzip.encode(payload);
    Object? last;
    for (final host in catalogHosts.take(2)) {
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final values = _myDouyinPlaybackQuery(
        deviceId: deviceId,
        installId: installId,
        cdid: cdid,
      );
      final signed = signer.signKeysMyDouyin(
        values,
        gzipBody,
        stamp,
        _myDouyinPlaybackKeys,
      );
      final result = await _post(host, _playerPath, signed, gzipBody, {
        'User-Agent': _myDouyinUa,
        'Accept': 'application/json; charset=utf-8,application/x-protobuf',
        'Content-Type': 'application/json; charset=utf-8',
        'Content-Encoding': 'gzip',
        'X-SS-DP': '8662',
        'Lc': '101',
        'X-XS-From-Web': '0',
        'X-Reading-Request':
            '$stamp-${Random.secure().nextInt(1 << 31)}',
      }, '播放');
      if (result.error != null ||
          result.status != 200 ||
          result.bytes.isEmpty) {
        last = result.error ?? 'HTTP ${result.status}';
        continue;
      }
      try {
        final root = jsonDecode(utf8.decode(result.bytes));
        if (root is! Map) throw StateError('播放模型不是对象');
        final code = '${root['code'] ?? 0}';
        trace.add('播放业务码=$code');
        if (code != '0') throw StateError('播放模型业务码 $code');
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
        trace.add('播放解析失败：${_safeError(error)}');
      }
    }
    throw StateError(
      last == null ? trace.text : '${trace.text}\n播放失败：${_safeError(last)}',
    );
  }

  Future<({String deviceId, String installId, String cdid, String openudid})>
  register({String source = '新注册'}) async {
    Object? last;
    for (final host in _registerHosts) {
      try {
        final created = await _registerOn(host);
        trace.add('设备注册 $host HTTP 200 结果=有效 来源=$source');
        return created;
      } catch (error) {
        last = error;
        trace.add('设备注册 $host 结果=无效 ${_safeError(error)}');
      }
    }
    throw StateError('设备注册失败：${_safeError(last)}');
  }

  Future<Drama?> _playerDirectory(
    String seriesId,
    CatalogIdentity identity,
  ) async {
    final body = utf8.encode(
      jsonEncode({
        'biz_param': {
          'detail_page_version': 0,
          'need_all_video_definition': false,
          'need_mp4_align': false,
          'source': 7,
          'use_os_player': false,
          'use_server_dns': false,
        },
        'dr_scene': 'player',
        'series_id': seriesId,
      }),
    );
    var stamp = DateTime.now().millisecondsSinceEpoch;
    stamp = (stamp ~/ 1000) * 1000;
    final values = _directoryQuery(identity);
    V5Signed? signed;
    var ticket = 0;
    for (var attempt = 0; attempt < 4; attempt++) {
      values['ts'] = '${stamp ~/ 1000}';
      signed = signer.signKeysMyDouyin(
        values,
        body,
        stamp,
        _directoryQueryKeys,
      );
      final match = RegExp(r'(?:^|&)_rticket=([0-9]+)$').firstMatch(signed.query);
      if (match == null) {
        throw StateError('目录签名缺少请求票据');
      }
      ticket = int.parse(match.group(1)!);
      if (ticket ~/ 1000 == stamp ~/ 1000) break;
      stamp = (ticket ~/ 1000) * 1000;
    }
    if (signed == null || ticket ~/ 1000 != stamp ~/ 1000) {
      throw StateError('目录签名票据越过了时间窗口');
    }
    for (final host in catalogHosts.take(2)) {
      final result = await _post(host, _directoryPlayerPath, signed, body, {
        'User-Agent': _directoryUa,
        'Accept': 'application/json; charset=utf-8,application/x-protobuf',
        'Content-Type': 'application/json; charset=UTF-8',
        'X-SS-DP': '8662',
        'X-XS-From-Web': '0',
        'X-Tt-Request-Tag': 't=0;n=0',
        'Lc': '101',
        'X-Reading-Request':
            '$ticket-${Random.secure().nextInt(1 << 31)}',
      }, '目录');
      if (result.error != null || result.status != 200 || result.bytes.isEmpty) {
        continue;
      }
      try {
        final decoded = jsonDecode(utf8.decode(result.bytes));
        if (decoded is! Map) {
          trace.add('目录 $host 正文不是对象');
          continue;
        }
        final drama = parsePreloadDrama(decoded, seriesId);
        trace.add('目录 $host 分集=${drama.episodes.length}');
        return Drama(
          id: drama.id,
          title: drama.title,
          cover: drama.cover,
          intro: drama.intro,
          source: '播放器分集目录',
          episodes: drama.episodes,
        );
      } on FormatException catch (error) {
        trace.add('目录 $host ${error.message}');
      }
    }
    return null;
  }

  Future<Drama?> _preload(
    String host,
    String seriesId,
    List<int> body,
    Map<String, String> values,
  ) async {
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final signed = signer.signKeys(values, body, stamp, [
      ...values.keys.toList()..sort(),
      '_rticket',
    ]);
    final result = await _post(host, _detailPath, signed, body, const {
      'User-Agent':
          'com.phoenix.read/73532 (Linux; U; Android 16; zh_CN; 25053RT47C; Build/BP2A.250605.031.A3; Cronet/TTNetVersion:04657795 2026-01-23 QuicVersion:c67e9834 2025-09-08)',
      'Accept': 'application/json',
      'Content-Type': 'application/json; charset=utf-8',
      'X-XS-From-Web': '0',
      'Sdk-Version': '2',
      'X-SS-DP': '8662',
    }, '预加载');
    if (result.error != null || result.status != 200 || result.bytes.isEmpty) {
      return null;
    }
    Map<dynamic, dynamic>? json;
    try {
      final decoded = jsonDecode(utf8.decode(result.bytes));
      if (decoded is Map) json = decoded;
    } catch (_) {
      trace.add('预加载 $host 正文不是 JSON');
      return null;
    }
    if (json == null) {
      trace.add('预加载 $host 正文不是对象');
      return null;
    }
    final code = '${json['code'] ?? ''}';
    trace.add('预加载 $host 业务码=$code');
    try {
      final drama = parsePreloadDrama(json, seriesId);
      trace.add('预加载 $host 分集=${drama.episodes.length}');
      return drama;
    } on FormatException catch (error) {
      trace.add('预加载 $host ${error.message}');
      return null;
    }
  }

  Future<_Wire> _post(
    String host,
    String path,
    V5Signed signed,
    List<int> body,
    Map<String, String> headers,
    String stage,
  ) async {
    try {
      final response = await client
          .post(
            Uri.parse('https://$host$path?${signed.query}'),
            headers: {...headers, ...signed.headers},
            body: body,
          )
          .timeout(const Duration(seconds: 20));
      trace.add(
        '$stage $host HTTP ${response.statusCode} 正文${response.bodyBytes.length}字节',
      );
      return _Wire(response.statusCode, response.bodyBytes);
    } on TimeoutException {
      trace.add('$stage $host 超时');
      return const _Wire(0, [], error: '超时');
    } on SocketException {
      trace.add('$stage $host 连接失败');
      return const _Wire(0, [], error: '连接失败');
    } catch (error) {
      trace.add('$stage $host ${_safeError(error)}');
      return _Wire(0, const [], error: _safeError(error));
    }
  }

  Future<({String deviceId, String installId, String cdid, String openudid})>
  _registerOn(String host) async {
    final random = Random.secure();
    String hex(int count) => List.generate(
      count,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    String uuid() {
      final bytes = List<int>.generate(16, (_) => random.nextInt(256));
      bytes[6] = (bytes[6] & 0x0f) | 0x40;
      bytes[8] = (bytes[8] & 0x3f) | 0x80;
      final text = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      return '${text.substring(0, 8)}-${text.substring(8, 12)}-${text.substring(12, 16)}-${text.substring(16, 20)}-${text.substring(20)}';
    }

    final cdid = uuid();
    final openudid = hex(8);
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
          'openudid': openudid,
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
    final response = await client
        .post(
          Uri.https(host, '/service/2/device_register/', {
            'tt_data': 'a',
            'cronet_version': '8d40f833_2026-03-03',
            'ttnet_version': '4.2.243.31-douyin',
            'use_store_region_cookie': '1',
          }),
          headers: {
            'User-Agent':
                'com.phoenix.read/72232 (Linux; U; Android 16; zh_CN; 25053RT47C; Build/BP2A.250605.031.A3)',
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
    trace.add(
      '设备注册 $host HTTP ${response.statusCode} 正文${response.bodyBytes.length}字节',
    );
    if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
      throw StateError('HTTP ${response.statusCode}');
    }
    final root = jsonDecode(utf8.decode(response.bodyBytes));
    if (root is! Map) throw StateError('响应不是对象');
    final deviceId = '${root['device_id_str'] ?? root['device_id'] ?? ''}';
    final installId = '${root['install_id_str'] ?? root['install_id'] ?? ''}';
    if (!RegExp(r'^[1-9]\d{5,}$').hasMatch(deviceId) ||
        !RegExp(r'^[1-9]\d{5,}$').hasMatch(installId)) {
      throw StateError('没有有效身份');
    }
    return (
      deviceId: deviceId,
      installId: installId,
      cdid: cdid,
      openudid: openudid,
    );
  }
}

class _Wire {
  const _Wire(this.status, this.bytes, {this.error});
  final int status;
  final List<int> bytes;
  final String? error;
}

const _myDouyinPlaybackKeys = [
  'device_platform',
  'os',
  'ssmix',
  '_rticket',
  'cdid',
  'channel',
  'aid',
  'app_name',
  'version_code',
  'version_name',
  'manifest_version_code',
  'update_version_code',
  'resolution',
  'dpi',
  'device_type',
  'device_brand',
  'language',
  'os_api',
  'os_version',
  'ac',
  'host_abi',
  'dragon_device_type',
  'pv_player',
  'compliance_status',
  'need_personal_recommend',
  'player_so_load',
  'is_android_pad_screen',
  'iid',
  'device_id',
];

const _directoryQueryKeys = [
  'iid',
  'device_id',
  'ac',
  'channel',
  'aid',
  'app_name',
  'cdid',
  'version_code',
  'version_name',
  'device_platform',
  'os',
  'ssmix',
  'device_type',
  'device_brand',
  'language',
  'os_api',
  'os_version',
  'manifest_version_code',
  'resolution',
  'dpi',
  'update_version_code',
  'host_abi',
  'dragon_device_type',
  'pv_player',
  'compliance_status',
  'need_personal_recommend',
  'player_so_load',
  'is_android_pad_screen',
  'openudid',
  'ts',
  '_rticket',
];

Map<String, String> _myDouyinPlaybackQuery({
  required String deviceId,
  required String installId,
  required String cdid,
}) => {
  'device_platform': 'android',
  'os': 'android',
  'ssmix': 'a',
  'cdid': cdid,
  'channel': 'xiaomi_8662_64',
  'aid': '8662',
  'app_name': 'novelread',
  'version_code': '74332',
  'version_name': '7.4.3.32',
  'manifest_version_code': '74332',
  'update_version_code': '74332',
  'resolution': '1200*2670',
  'dpi': '460',
  'device_type': '23127PN0CC',
  'device_brand': 'Xiaomi',
  'language': 'zh',
  'os_api': '34',
  'os_version': '14',
  'ac': 'wifi',
  'host_abi': 'arm64-v8a',
  'dragon_device_type': 'phone',
  'pv_player': '74332',
  'compliance_status': '0',
  'need_personal_recommend': '1',
  'player_so_load': '1',
  'is_android_pad_screen': '0',
  'iid': installId,
  'device_id': deviceId,
};

Map<String, String> _directoryQuery(CatalogIdentity identity) => {
  'iid': identity.installId,
  'device_id': identity.deviceId,
  'ac': 'wifi',
  'channel': 'xiaomi_8662_64',
  'aid': '8662',
  'app_name': 'novelread',
  'cdid': identity.cdid,
  'version_code': '73932',
  'version_name': '7.3.9.32',
  'device_platform': 'android',
  'os': 'android',
  'ssmix': 'a',
  'device_type': '23127PN0CC',
  'device_brand': 'Xiaomi',
  'language': 'zh',
  'os_api': '34',
  'os_version': '14',
  'manifest_version_code': '73932',
  'resolution': '1200*2670',
  'dpi': '460',
  'update_version_code': '73932',
  'host_abi': 'arm64-v8a',
  'dragon_device_type': 'phone',
  'pv_player': '73932',
  'compliance_status': '0',
  'need_personal_recommend': '1',
  'player_so_load': '1',
  'is_android_pad_screen': '0',
  'openudid': identity.openudid,
};

Map<String, String> _oneShotQuery() {
  final random = Random.secure();
  String id() {
    final text = List.generate(16, (_) => '${random.nextInt(10)}').join();
    return '1${text.substring(1)}';
  }

  return {
    'ac': 'wifi',
    'aid': '8662',
    'app_name': 'novelread',
    'channel': 'update_64',
    'device_brand': 'Redmi',
    'device_id': id(),
    'device_platform': 'android',
    'device_type': '25053RT47C',
    'dpi': '520',
    'iid': id(),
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
}

String _safeError(Object? error) {
  final text = error is FormatException
      ? error.message
      : error is StateError
      ? error.message
      : '${error.runtimeType}';
  return text
      .replaceAll(RegExp(r'\b\d{16,}\b'), '[标识]')
      .replaceAll('\n', ' | ');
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
