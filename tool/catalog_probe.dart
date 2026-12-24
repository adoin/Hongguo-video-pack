import 'dart:convert';
import 'dart:io';

import 'package:hongguo_studio/data/api_package.dart';
import 'package:hongguo_studio/data/catalog_session.dart';
import 'package:hongguo_studio/data/resolver_feed.dart';
import 'package:hongguo_studio/data/v5_playback_signer.dart';
import 'package:http/http.dart' as http;

/// Prints a sanitized catalog/playback report. No device ids, URLs, or keys.
///
/// From the repository root:
/// `dart run tool/catalog_probe.dart`
/// Optional argument: a series id or a page URL containing one.
Future<void> main(List<String> args) async {
  final targets = args.isEmpty
      ? const {'7671966197985856536': '持械入宋', '7697459724635098174': '全球死考'}
      : {for (final arg in args) _seriesId(arg): arg};
  final constantsFile = File('assets/protocol/v5/playback-v5-constants.json');
  if (!await constantsFile.exists()) {
    stderr.writeln('找不到播放签名常量。请在仓库根目录运行。');
    exit(2);
  }
  final bundled = jsonDecode(await constantsFile.readAsString());
  if (bundled is! Map) {
    stderr.writeln('播放签名常量无效。');
    exit(2);
  }
  final bundledVersion = (await File(
    'assets/protocol/v5/resolver-version.txt',
  ).readAsString()).trim();
  final client = http.Client();
  final selected = await _selectConstants(client, bundled, bundledVersion);
  final signer = V5PlaybackSigner(
    V5Constants.fromJson(selected.json),
    source: selected.source,
  );
  var failed = false;
  stdout.writeln(
    '旧访客文件=${_legacyVisitorPresent() ? '存在，本次探测不使用' : '未在常见目录发现'}',
  );
  try {
    for (final entry in targets.entries) {
      stdout.writeln('--- ${entry.value} ---');
      final trace = ResolveTrace();
      final session = CatalogSession(
        http: client,
        signer: signer,
        trace: trace,
      );
      try {
        final drama = await session.fetchDrama(
          entry.key,
          registered: () async {
            final created = await session.register();
            return (
              deviceId: created.deviceId,
              installId: created.installId,
              cdid: created.cdid,
              openudid: created.openudid,
              source: '新注册',
            );
          },
        );
        stdout.writeln('目录=成功 分集=${drama.episodes.length}');
        final identity = await session.register();
        final model = await session.fetchModel(
          drama.episodes.first.id,
          deviceId: identity.deviceId,
          installId: identity.installId,
          cdid: identity.cdid,
        );
        stdout.writeln(_modelSummary(model));
      } catch (error) {
        failed = true;
        final message = error is StateError
            ? error.message
            : error is FormatException
            ? error.message
            : error.runtimeType.toString();
        stdout.writeln('目录=失败');
        stdout.writeln(message);
      }
      if (trace.text.isNotEmpty) stdout.writeln(trace.text);
    }
  } finally {
    client.close();
  }
  exit(failed ? 1 : 0);
}

Future<({Map<dynamic, dynamic> json, String source})> _selectConstants(
  http.Client client,
  Map<dynamic, dynamic> bundled,
  String bundledVersion,
) async {
  final fallback = '内置 $bundledVersion';
  try {
    final remote = await scanResolverFeeds(client, [
      ...feedUrls(),
      resolverDataFeed,
    ]);
    if (remote == null) {
      stdout.writeln('签名常量=$fallback；没有可用的远程副本');
      return (json: bundled, source: fallback);
    }
    if (ApiPackage.compareVersions(remote.version, bundledVersion) <= 0) {
      stdout.writeln('签名常量=$fallback；远程 ${remote.version} 不高于内置');
      return (json: bundled, source: fallback);
    }
    try {
      final json = remote.constants;
      V5Constants.fromJson(json);
      final source = '远程 ${remote.version}';
      stdout.writeln('签名常量=$source');
      return (json: json, source: source);
    } catch (_) {
      stdout.writeln('签名常量=$fallback；远程常量校验失败');
      return (json: bundled, source: fallback);
    }
  } catch (_) {
    stdout.writeln('签名常量=$fallback；远程副本不可用');
    return (json: bundled, source: fallback);
  }
}

String _seriesId(String input) {
  final match = RegExp(r'(\d{10,32})').firstMatch(input);
  if (match == null) {
    stderr.writeln('参数里没有剧集 ID。');
    exit(2);
  }
  return match.group(1)!;
}

String _modelSummary(Map<String, dynamic> model) {
  final raw = model['video_list'];
  final rows = raw is Map
      ? raw.values
      : raw is List
      ? raw
      : const [];
  var playable = 0;
  var keyed = 0;
  for (final row in rows) {
    if (row is! Map) continue;
    final meta = row['video_meta'];
    final codec = meta is Map ? '${meta['codec_type'] ?? ''}' : '';
    if (codec.toLowerCase().contains('bytevc2')) continue;
    final url = '${row['main_url'] ?? ''}';
    if (!url.startsWith('https://')) continue;
    playable++;
    final encrypted = row['encrypt_info'];
    if (encrypted is Map && '${encrypted['spade_a'] ?? ''}'.isNotEmpty) {
      keyed++;
    }
  }
  return '播放档位=$playable 带密钥=$keyed';
}

bool _legacyVisitorPresent() {
  final roots = <String>[
    Platform.environment['APPDATA'] ?? '',
    Platform.environment['HOME'] ?? '',
  ].where((root) => root.isNotEmpty);
  const names = [
    'visitor-v1.json',
    'tv-visitor-v1.json',
    'search-visitor.json',
  ];
  for (final root in roots) {
    for (final folder in ['Hongguo Studio', 'hongguo_studio']) {
      for (final name in names) {
        if (File('$root/$folder/data/$name').existsSync()) return true;
      }
    }
  }
  return false;
}
