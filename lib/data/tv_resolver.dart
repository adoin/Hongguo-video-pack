import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../domain/drama.dart';
import '../services/api_packages.dart';
import '../services/app_logs.dart';
import '../services/app_storage.dart';
import 'catalog_session.dart';
import 'api_package.dart';
import 'v5_playback_signer.dart';
import 'visitor_identity.dart';

export 'catalog_session.dart' show parsePreloadDrama, ResolveTrace;

const _registerHost = 'log5-applog-lf.fqnovel.com';
const _registerUa =
    'com.phoenix.read/72232 (Linux; U; Android 16; zh_CN; 25053RT47C; Build/BP2A.250605.031.A3)';

/// Anonymous catalog and playback resolution.
///
/// Episode lists first try the signed preload detail route, then the registered
/// player directory. Playable addresses use the gzip player route with the
/// MyDouyin-compatible v5 envelope. Signing is pure Dart on every platform.
class TvResolver {
  TvResolver({
    http.Client? client,
    this.directory,
    V5PlaybackSigner? signer,
    this.loadSigner,
  }) : _http = client ?? http.Client(),
       _ownsClient = client == null,
       _signerOverride = signer;

  final http.Client _http;
  final bool _ownsClient;
  final Future<Directory> Function()? directory;
  final V5PlaybackSigner? _signerOverride;
  final Future<V5PlaybackSigner> Function()? loadSigner;
  final trace = ResolveTrace();
  _PlaybackIdentity? _identity;
  bool _identityFromDisk = false;
  Future<V5PlaybackSigner>? _signer;
  String? _signerKey;

  void close() {
    if (_ownsClient) _http.close();
  }

  Future<Drama> fetchDrama(String seriesId, {DirectorySource? source}) async {
    if (!RegExp(r'^[1-9]\d{0,31}$').hasMatch(seriesId)) {
      throw const FormatException('剧集 ID 无效');
    }
    trace.steps.clear();
    final session = CatalogSession(
      http: _http,
      signer: await _playbackSigner(),
      trace: trace,
    );
    return session.fetchDrama(
      seriesId,
      source: source,
      registered: () async {
        final identity = await _identityForPlayback();
        return (
          deviceId: identity.deviceId,
          installId: identity.installId,
          cdid: identity.cdid,
          openudid: identity.openudid,
          source: _identityFromDisk ? '沿用本机记录' : '新注册',
        );
      },
    );
  }

  Future<Map<String, dynamic>> fetchModel(String episodeId) async {
    if (!RegExp(r'^[1-9]\d{0,31}$').hasMatch(episodeId)) {
      throw const FormatException('分集 ID 无效');
    }
    final identity = await _identityForPlayback();
    final session = CatalogSession(
      http: _http,
      signer: await _playbackSigner(),
      trace: trace,
    );
    try {
      return await session.fetchModel(
        episodeId,
        deviceId: identity.deviceId,
        installId: identity.installId,
        cdid: identity.cdid,
      );
    } catch (error) {
      AppLogs.shared.add(LogLevel.warning, '取流', '播放模型请求未完成。');
      rethrow;
    }
  }

  Future<_PlaybackIdentity> _identityForPlayback() async {
    final cached = _identity;
    if (cached != null) return cached;
    final file = await _identityFile();
    if (file != null && await file.exists()) {
      try {
        final saved = jsonDecode(await file.readAsString());
        if (saved is Map && saved['version'] == 1) {
          _identityFromDisk = true;
          return _identity = _PlaybackIdentity(
            saved['device_id'] as String,
            saved['install_id'] as String,
            saved['cdid'] as String,
            '${saved['openudid'] ?? ''}'.isEmpty
                ? _randomOpenUdid()
                : '${saved['openudid']}',
          );
        }
      } catch (_) {
        /* Register again when the local file is unreadable. */
      }
    }
    _identityFromDisk = false;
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
          'openudid': created.openudid,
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
    return _PlaybackIdentity(deviceId, installId, cdid, openudid);
  }

  Future<V5PlaybackSigner> _playbackSigner() {
    final override = _signerOverride;
    if (override != null) return Future.value(override);
    final key = ApiPackages.shared.resolverLabel;
    if (_signer != null && _signerKey == key) return _signer!;
    _signerKey = key;
    return _signer = _loadSigner();
  }

  Future<V5PlaybackSigner> _loadSigner() async {
    final loader = loadSigner;
    if (loader != null) return loader();
    final dev = File('assets/protocol/v5/playback-v5-constants.json');
    if (!await dev.exists()) {
      throw StateError('播放签名常量不在当前目录，安装包应改走内置资源。');
    }
    final json = jsonDecode(await dev.readAsString());
    if (json is! Map) throw StateError('播放签名常量无效');
    return V5PlaybackSigner(V5Constants.fromJson(json));
  }
}

String _randomOpenUdid() {
  final random = Random.secure();
  return List.generate(
    8,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

class _PlaybackIdentity {
  const _PlaybackIdentity(
    this.deviceId,
    this.installId,
    this.cdid,
    this.openudid,
  );
  final String deviceId, installId, cdid, openudid;
}
