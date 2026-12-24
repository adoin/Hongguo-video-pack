import 'dart:convert';
import 'dart:io';

import 'package:hongguo_studio/data/catalog_session.dart';
import 'package:hongguo_studio/data/media_crypto.dart';
import 'package:hongguo_studio/data/v5_playback_signer.dart';
import 'package:http/http.dart' as http;

/// Daily playback healthcheck. Prints sanitized stage results only.
///
/// From the repository root:
/// `dart run tool/playback_healthcheck.dart`
Future<void> main() async {
  final ffmpeg = Platform.environment['HONGGUO_FFMPEG'] ?? 'ffmpeg';
  final ffprobe = Platform.environment['HONGGUO_FFPROBE'] ?? 'ffprobe';
  if (!await _hasTool(ffmpeg) || !await _hasTool(ffprobe)) {
    _fail('播放解码', '找不到 ffmpeg/ffprobe');
  }

  final client = http.Client();
  try {
    final hot = await _hotDramas(client);
    stdout.writeln('热播榜=成功 条目=${hot.length}');

    final constantsFile = File('assets/protocol/v5/playback-v5-constants.json');
    if (!await constantsFile.exists()) {
      _fail('分集目录', '找不到播放签名常量');
    }
    final bundled = jsonDecode(await constantsFile.readAsString());
    if (bundled is! Map) _fail('分集目录', '播放签名常量无效');
    final signer = V5PlaybackSigner(V5Constants.fromJson(bundled));
    final session = CatalogSession(http: client, signer: signer);

    var stage = '分集目录';
    Object? lastError;
    for (final drama in hot.take(5)) {
      try {
        stage = '分集目录';
        final loaded = await session.fetchDrama(
          drama.id,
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
        if (loaded.episodes.isEmpty) {
          throw StateError('分集列表为空');
        }
        stdout.writeln('分集目录=成功 分集=${loaded.episodes.length}');

        stage = '取流解析';
        final identity = await session.register();
        final model = await session.fetchModel(
          loaded.episodes.first.id,
          deviceId: identity.deviceId,
          installId: identity.installId,
          cdid: identity.cdid,
        );
        final media = _pickPlayable(model);
        stdout.writeln(
          '取流解析=成功 画质=${media.quality} 密钥=${media.key == null ? '无' : '有'}',
        );

        stage = '播放解码';
        await _decode(ffmpeg, ffprobe, media);
        stdout.writeln('播放解码=成功');
        stdout.writeln('健康检查=通过');
        return;
      } catch (error) {
        lastError = error;
        stdout.writeln('热播剧目未通过，改试下一部');
      }
    }
    _fail(stage, _safe(lastError) ?? '热播榜前几部都没有通过');
  } on _StageFailure {
    rethrow;
  } catch (error) {
    _fail('热播榜', _safe(error) ?? '热播榜读取失败');
  } finally {
    client.close();
  }
}

Future<List<({String id, String title})>> _hotDramas(http.Client client) async {
  final response = await client
      .get(
        Uri.https('hongguoduanju.com', '/rank/hot-drama'),
        headers: const {
          'Accept': 'text/html',
          'User-Agent': 'Mozilla/5.0',
          'Referer': 'https://hongguoduanju.com/',
        },
      )
      .timeout(const Duration(seconds: 25));
  if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
    _fail('热播榜', 'HTTP ${response.statusCode}');
  }
  final html = utf8.decode(response.bodyBytes);
  final dramas = _parseHotDramas(html);
  if (dramas.isEmpty) _fail('热播榜', '没有可用剧集');
  return dramas;
}

List<({String id, String title})> _parseHotDramas(String html) {
  const marker = '"rankList":';
  final at = html.indexOf(marker);
  if (at < 0) _fail('热播榜', '页面没有榜单数据');
  final start = html.indexOf('[', at);
  if (start < 0) _fail('热播榜', '榜单数据格式无效');
  var depth = 0;
  var end = -1;
  for (var i = start; i < html.length; i++) {
    final ch = html[i];
    if (ch == '[') depth++;
    if (ch == ']') {
      depth--;
      if (depth == 0) {
        end = i + 1;
        break;
      }
    }
  }
  if (end < 0) _fail('热播榜', '榜单数据不完整');
  final decoded = jsonDecode(html.substring(start, end));
  if (decoded is! List) _fail('热播榜', '榜单不是列表');
  final dramas = <({String id, String title})>[];
  final seen = <String>{};
  for (final row in decoded) {
    if (row is! Map) continue;
    final id = '${row['seriesId'] ?? row['series_id'] ?? row['id'] ?? ''}';
    final title = '${row['title'] ?? row['series_title'] ?? ''}';
    if (!RegExp(r'^[1-9]\d{0,31}$').hasMatch(id) || !seen.add(id)) continue;
    dramas.add((id: id, title: title));
  }
  return dramas;
}

({String url, String? key, int quality}) _pickPlayable(
  Map<String, dynamic> model,
) {
  final raw = model['video_list'];
  final rows = raw is Map
      ? raw.values
      : raw is List
      ? raw
      : const [];
  ({String url, String? key, int quality})? chosen;
  for (final row in rows) {
    if (row is! Map) continue;
    final meta = row['video_meta'];
    final codec = meta is Map ? '${meta['codec_type'] ?? ''}' : '';
    if (codec.toLowerCase().contains('bytevc2')) continue;
    var url = '${row['main_url'] ?? ''}';
    final seed = '${model['key_seed'] ?? ''}';
    try {
      url = mediaAddress(url, seed);
    } catch (_) {
      continue;
    }
    if (!url.startsWith('https://')) continue;
    String? key;
    final encrypted = row['encrypt_info'];
    if (encrypted is Map && '${encrypted['spade_a'] ?? ''}'.isNotEmpty) {
      try {
        key = contentKey('${encrypted['spade_a']}');
      } catch (_) {
        continue;
      }
    }
    final width =
        int.tryParse('${meta is Map ? meta['vwidth'] ?? '' : ''}') ?? 0;
    final height =
        int.tryParse('${meta is Map ? meta['vheight'] ?? '' : ''}') ?? 0;
    final quality = width > 0 && height > 0
        ? (width < height ? width : height)
        : int.tryParse(
                RegExp(r'\d+')
                        .firstMatch(
                          '${meta is Map ? meta['definition'] ?? '' : ''}',
                        )
                        ?.group(0) ??
                    '',
              ) ??
              0;
    if (quality <= 0) continue;
    final candidate = (url: url, key: key, quality: quality);
    if (chosen == null ||
        (candidate.quality <= 720 && candidate.quality > chosen.quality) ||
        (chosen.quality > 720 && candidate.quality < chosen.quality)) {
      chosen = candidate;
    }
  }
  if (chosen == null) _fail('取流解析', '没有可播放地址');
  if (chosen.key == null || chosen.key!.length != 32) {
    _fail('取流解析', '没有有效解密密钥');
  }
  return chosen;
}

Future<void> _decode(
  String ffmpeg,
  String ffprobe,
  ({String url, String? key, int quality}) media,
) async {
  final folder = await Directory.systemTemp.createTemp('playback-health-');
  final sample = File('${folder.path}/sample.mp4');
  final frame = File('${folder.path}/frame.png');
  try {
    final download = await HttpClient()
        .getUrl(Uri.parse(media.url))
        .timeout(const Duration(seconds: 20));
    download.headers.set('Referer', 'https://novel.snssdk.com/');
    download.headers.set('Range', 'bytes=0-4194303');
    download.headers.set('User-Agent', 'Mozilla/5.0');
    final response = await download.close().timeout(
      const Duration(seconds: 30),
    );
    if (response.statusCode != 200 && response.statusCode != 206) {
      _fail('播放解码', '媒体下载 HTTP ${response.statusCode}');
    }
    final bytes = await response.fold<List<int>>(<int>[], (all, chunk) {
      all.addAll(chunk);
      return all;
    });
    if (bytes.length < 1024) _fail('播放解码', '媒体数据过短');
    await sample.writeAsBytes(bytes, flush: true);

    final probe = await Process.run(ffprobe, [
      '-v',
      'error',
      '-select_streams',
      'v:0',
      '-show_entries',
      'stream=codec_name,width,height',
      '-of',
      'csv=p=0',
      if (media.key != null) ...['-decryption_key', media.key!],
      sample.path,
    ]);
    if (probe.exitCode != 0) {
      _fail('播放解码', 'ffprobe 无法识别视频流');
    }
    final probeText = '${probe.stdout}'.trim();
    if (probeText.isEmpty) _fail('播放解码', '没有视频流');

    final decoded = await Process.run(ffmpeg, [
      '-hide_banner',
      '-loglevel',
      'error',
      '-nostdin',
      '-threads',
      '2',
      if (media.key != null) ...['-decryption_key', media.key!],
      '-i',
      sample.path,
      '-frames:v',
      '1',
      '-f',
      'image2',
      frame.path,
    ]);
    if (decoded.exitCode != 0 ||
        !await frame.exists() ||
        await frame.length() < 32) {
      _fail('播放解码', '未能解出视频帧');
    }
  } on _StageFailure {
    rethrow;
  } catch (error) {
    _fail('播放解码', _safe(error) ?? '解码失败');
  } finally {
    try {
      await folder.delete(recursive: true);
    } catch (_) {}
  }
}

Future<bool> _hasTool(String executable) async {
  try {
    final result = await Process.run(executable, ['-version']);
    return result.exitCode == 0;
  } catch (_) {
    return false;
  }
}

Never _fail(String stage, String reason) {
  stderr.writeln('阶段=$stage 失败：$reason');
  exit(1);
}

String? _safe(Object? error) {
  if (error == null) return null;
  final text = error is _StageFailure
      ? error.message
      : error is StateError
      ? error.message
      : error is FormatException
      ? error.message
      : error.runtimeType.toString();
  return text
      .replaceAll(RegExp(r'https?://\S+'), '[链接]')
      .replaceAll(RegExp(r'\b\d{16,}\b'), '[标识]')
      .replaceAll(RegExp(r'\b[a-fA-F0-9]{32,}\b'), '[密钥]');
}

class _StageFailure implements Exception {
  _StageFailure(this.message);
  final String message;
}
