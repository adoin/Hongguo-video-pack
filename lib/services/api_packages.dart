import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../data/api_package.dart';
import '../data/resolver_feed.dart';
import 'app_logs.dart';
import 'app_storage.dart';

export '../data/resolver_feed.dart'
    show feedUrls, readApiFeed, resolverDataFeed, scanResolverFeeds;

typedef ApiPackageDownload = ({String version, String digest, Uint8List bytes});

final class ApiPackages {
  ApiPackages({required this.cache, required this.fetch, this.fetchResolver});

  static final shared = ApiPackages(
    cache: () async => File(
      p.join((await appSupportDirectory()).path, 'data', 'api-package.json'),
    ),
    fetch: _GithubPackages().latest,
    fetchResolver: _GithubPackages().latestResolver,
  );

  final Future<File> Function() cache;
  final Future<ApiPackageDownload?> Function(String currentVersion) fetch;
  final Future<ResolverMaterial?> Function()? fetchResolver;
  ApiPackage _current = ApiPackage.bundled;
  ApiPackage get current => _current;
  ResolverMaterial? _resolver;
  String _resolverVersion = ResolverMaterial.bundledVersion;
  Uint8List? _rulesBytes;
  String? _rulesDigest;

  /// Remote constants newer than the copy bundled in the app.
  ResolverMaterial? get resolver {
    final material = _resolver;
    if (material == null) return null;
    if (ApiPackage.compareVersions(material.version, ResolverMaterial.bundledVersion) <=
        0) {
      return null;
    }
    return material;
  }

  String get resolverLabel => resolver == null
      ? '内置 ${ResolverMaterial.bundledVersion}'
      : '远程 ${resolver!.version}';
  Future<void>? _refresh;

  Future<void> initialize() async {
    try {
      final file = await cache();
      if (!await file.exists() ||
          await file.length() > ApiPackage.maxBytes * 4) {
        return;
      }
      final saved =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      if (saved['body'] is String && saved['digest'] is String) {
        try {
          final bytes = base64Decode(saved['body'] as String);
          final package = _verify(bytes, saved['digest'] as String);
          if (ApiPackage.compareVersions(package.version, _current.version) >
              0) {
            _current = package;
            _rulesBytes = bytes;
            _rulesDigest = saved['digest'] as String;
          }
        } on Object {
          AppLogs.shared.add(LogLevel.debug, 'API 包', '已缓存的规则无效，改用内置规则');
        }
      }
      _restoreResolver(saved['resolver']);
    } on Object {
      AppLogs.shared.add(LogLevel.debug, 'API 包', '无法读取本地规则包');
    }
  }

  void _restoreResolver(Object? saved) {
    if (saved is! Map) return;
    try {
      final material = ResolverMaterial(
        saved['version'] as String,
        base64Decode(saved['body'] as String),
      );
      ResolverMaterial.verifyDigest(material, saved['digest'] as String);
      _validateStored(material);
      if (ApiPackage.compareVersions(material.version, _resolverVersion) > 0) {
        _resolver = material;
        _resolverVersion = material.version;
      }
    } on Object {
      AppLogs.shared.add(LogLevel.warning, '签名常量', '已缓存的远程常量无效，改用内置副本');
    }
  }

  Future<void> refresh() =>
      _refresh ??= _download().whenComplete(() => _refresh = null);

  Future<void> _download() async {
    try {
      final result = await fetch(_current.version);
      if (result != null) {
        final package = _verify(result.bytes, result.digest);
        if (result.version != package.version) {
          throw const FormatException('API package tag mismatch');
        }
        if (ApiPackage.compareVersions(package.version, _current.version) > 0) {
          _current = package;
          _rulesBytes = result.bytes;
          _rulesDigest = result.digest;
          _acceptResolver(package.resolver);
          await _persist();
        }
      }
    } on Object {
      AppLogs.shared.add(LogLevel.debug, 'API 包', '检查更新失败，保留当前规则');
    }
    await _refreshResolver();
  }

  Future<void> _refreshResolver() async {
    final load = fetchResolver;
    if (load == null) return;
    try {
      final material = await load();
      if (material == null) {
        AppLogs.shared.add(LogLevel.debug, '签名常量', '没有可用的远程常量，保留当前副本');
        return;
      }
      if (ApiPackage.compareVersions(material.version, _resolverVersion) <= 0) {
        AppLogs.shared.add(
          LogLevel.debug,
          '签名常量',
          '远程 ${material.version} 不高于当前 $_resolverVersion，保留当前副本',
        );
        return;
      }
      _resolver = material;
      _resolverVersion = material.version;
      await _persist();
      AppLogs.shared.add(LogLevel.info, '签名常量', '已改用远程 ${material.version}');
    } on Object {
      AppLogs.shared.add(LogLevel.warning, '签名常量', '远程常量无效或不可用，保留当前副本');
    }
  }

  void _acceptResolver(ResolverMaterial? material) {
    if (material == null ||
        ApiPackage.compareVersions(material.version, _resolverVersion) <= 0) {
      return;
    }
    _resolver = material;
    _resolverVersion = material.version;
    AppLogs.shared.add(LogLevel.info, '签名常量', '已改用远程 ${material.version}');
  }

  Future<void> _persist() async {
    final file = await cache();
    final saved = <String, dynamic>{};
    if (await file.exists()) {
      try {
        final existing = jsonDecode(await file.readAsString());
        if (existing is Map<String, dynamic>) saved.addAll(existing);
      } on Object {
        saved.clear();
      }
    }
    if (_rulesBytes != null && _rulesDigest != null) {
      saved['digest'] = _rulesDigest;
      saved['body'] = base64Encode(_rulesBytes!);
    }
    if (_resolver != null) {
      saved['resolver'] = {
        'version': _resolver!.version,
        'digest': 'sha256:${sha256.convert(_resolver!.bytes)}',
        'body': base64Encode(_resolver!.bytes),
      };
    }
    if (saved.isEmpty) return;
    await file.parent.create(recursive: true);
    final pending = File('${file.path}.pending');
    try {
      await pending.writeAsString(jsonEncode(saved), flush: true);
      await pending.rename(file.path);
    } finally {
      if (await pending.exists()) await pending.delete();
    }
  }

  static ApiPackage _verify(Uint8List bytes, String digest) {
    if (bytes.length > ApiPackage.maxBytes ||
        digest != 'sha256:${sha256.convert(bytes)}') {
      throw const FormatException('Invalid API package digest');
    }
    return ApiPackage.decode(bytes);
  }
}

void _validateStored(ResolverMaterial material) {
  ResolverMaterial.decode({
    'schema': 1,
    'version': material.version,
    'digest': 'sha256:${sha256.convert(material.bytes)}',
    'body': base64Encode(material.bytes),
  });
}

final class _GithubPackages {
  static const _repo = 'adoin/Hongputao-api';
  static const _filename = 'hongputao-api.json';
  static const _metadataLimit = 128 * 1024;
  static const _timeout = Duration(seconds: 6);

  Future<ResolverMaterial?> latestResolver() async {
    final client = http.Client();
    try {
      return await scanResolverFeeds(client, [...feedUrls(), resolverDataFeed]);
    } finally {
      client.close();
    }
  }

  Future<ApiPackageDownload?> latest(String currentVersion) async {
    final configured = feedUrls();
    if (configured.length != 1 ||
        configured.single != 'https://adoin.github.io/Hongputao-api/feed.json') {
      return _staticLatest(currentVersion, configured);
    }
    if (!Platform.isWindows || !await _hasGithubCli()) {
      return _staticLatest(currentVersion, configured);
    }
    final metadata = await _ghBytes([
      'api',
      'repos/$_repo/releases/latest',
    ], _metadataLimit);
    final release = jsonDecode(utf8.decode(metadata)) as Map<String, dynamic>;
    final tag = release['tag_name'];
    if (release['draft'] != false ||
        release['prerelease'] != false ||
        tag is! String ||
        !tag.startsWith('v') ||
        !ApiPackage.isVersion(tag.substring(1))) {
      throw const FormatException('Invalid API package release');
    }
    final version = tag.substring(1);
    if (ApiPackage.compareVersions(version, currentVersion) <= 0) return null;
    final asset = (release['assets'] as List)
        .cast<Map<String, dynamic>>()
        .singleWhere((a) => a['name'] == _filename);
    final digest = asset['digest'];
    final id = asset['id'];
    if (asset['state'] != 'uploaded' ||
        asset['size'] is! int ||
        (asset['size'] as int) > ApiPackage.maxBytes ||
        id is! int ||
        digest is! String) {
      throw const FormatException('Invalid API package attachment');
    }
    final bytes = await _ghBytes([
      'api',
      'repos/$_repo/releases/assets/$id',
      '-H',
      'Accept: application/octet-stream',
    ], ApiPackage.maxBytes);
    return (version: version, digest: digest, bytes: bytes);
  }

  Future<ApiPackageDownload?> _staticLatest(
    String version,
    List<String> urls,
  ) async {
    final client = http.Client();
    try {
      return await fetchStaticApiPackage(
        client,
        urls,
        version,
        timeout: _timeout,
      );
    } finally {
      client.close();
    }
  }

  Future<bool> _hasGithubCli() async {
    final Process child;
    try {
      child = await Process.start('gh.exe', [
        'auth',
        'status',
        '--hostname',
        'github.com',
      ]);
    } on ProcessException catch (error) {
      if (error.errorCode == 2 || error.errorCode == 3) return false;
      rethrow;
    }
    try {
      final output = _readBytes(child.stdout, 8192);
      final errors = _readBytes(child.stderr, 8192);
      final result = await Future.wait([output, errors]).timeout(_timeout);
      if (await child.exitCode.timeout(_timeout) == 0) return true;
      final message = utf8.decode(result[0] + result[1], allowMalformed: true);
      if (message.contains('not logged into any GitHub hosts')) return false;
      throw StateError('GitHub CLI auth check failed');
    } finally {
      child.kill();
    }
  }

  Future<Uint8List> _ghBytes(List<String> arguments, int limit) async {
    final child = await Process.start('gh.exe', arguments);
    final errors = child.stderr.drain<void>();
    try {
      final bytes = await _readBytes(child.stdout, limit).timeout(_timeout);
      if (await child.exitCode.timeout(_timeout) != 0) {
        throw StateError('GitHub CLI request failed');
      }
      return bytes;
    } finally {
      child.kill();
      await errors;
    }
  }
}

Future<Uint8List> _readBytes(Stream<List<int>> stream, int limit) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    if (chunk.length > limit - builder.length) {
      throw const FormatException('API package response too large');
    }
    builder.add(chunk);
  }
  return builder.takeBytes();
}

/// Tries each build-configured host in order, including on invalid content.
Future<ApiPackageDownload?> fetchStaticApiPackage(
  http.Client client,
  List<String> urls,
  String currentVersion, {
  Duration timeout = const Duration(seconds: 6),
}) async {
  for (final url in urls.take(2)) {
    try {
      final json = await readApiFeed(client, url, timeout);
      // Older clients and the existing VPS mirror still read the schema 2 envelope.
      final envelope = json.containsKey('catalogPackage')
          ? json['catalogPackage'] as Map<String, dynamic>
          : json;
      final digest = envelope['digest'] as String;
      final bytes = base64Decode(envelope['body'] as String);
      final package = ApiPackages._verify(bytes, digest);
      if (json['version'] != package.version || envelope['version'] != package.version) {
        throw const FormatException('API package feed version mismatch');
      }
      if (ApiPackage.compareVersions(package.version, currentVersion) <= 0) {
        return null;
      }
      return (version: package.version, digest: digest, bytes: bytes);
    } on Object {
      // A failed origin cannot displace an already verified package.
    }
  }
  return null;
}
