import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:media_kit_video/media_kit_video.dart';
import '../data/hongguo_client.dart';
import '../data/v5/desktop_playback.dart';
import '../data/v5/model_source.dart';
import '../data/v5/sdi_session.dart';
import '../domain/drama.dart';
import 'playback_engine.dart';
import 'smoke_check.dart';

/// Real native renderer/decoder verification; no signed URLs or keys in reports.
Future<void> runPlaybackAcceptance() async {
  final directory = await Directory(
    '.local/playback-acceptance',
  ).create(recursive: true);
  final report = <String, dynamic>{
    'platform': Platform.operatingSystem,
    'passed': false,
  };
  final engine = NativePlaybackEngine();
  final video = VideoController(engine.player);
  final transport = http.Client();
  final probePath = Platform.environment['HONGPUTAO_PLAYBACK_PROBE'];
  final client = HongguoClient(
    client: transport,
    runtime: Platform.isWindows && probePath == null
        ? V5DesktopPlayback(transport)
        : null,
    resolvePlayback: probePath == null
        ? null
        : (episode) => _resolveProbe(probePath, episode),
  );
  runApp(
    MaterialApp(
      home: Scaffold(
        backgroundColor: Colors.black,
        body: Center(child: Video(controller: video)),
      ),
    ),
  );
  try {
    await engine.player.setVolume(0);
    report['stage'] = 'episode_list';
    final drama = await client.fetchDrama('7697459724635098174');
    if (drama.episodes.length < 2) throw StateError('Insufficient episodes');
    final samples = <Map<String, dynamic>>[];
    final indexes = [0, 1, if (drama.episodes.length > 3) 3];
    for (final i in indexes) {
      report['stage'] = 'model';
      final media = chooseQuality(
        await client.fetchVariants(drama.episodes[i], seriesId: drama.id),
        1080,
      );
      report['stage'] = 'render';
      await engine.open(media);
      await video.waitUntilFirstFrameRendered.timeout(
        const Duration(seconds: 45),
      );
      if (engine.position.inSeconds < 2) {
        await engine.player.stream.position
            .firstWhere((p) => p.inSeconds >= 2)
            .timeout(const Duration(seconds: 35));
      }
      final frame = await engine.player.screenshot(format: 'image/png');
      if (frame == null ||
          frame.isEmpty ||
          (engine.player.state.width ?? 0) <= 0) {
        throw StateError('No decoded frame');
      }
      await File('${directory.path}/episode-${i + 1}.png').writeAsBytes(frame);
      samples.add({
        'episode': i + 1,
        'quality': media.quality,
        'width': engine.player.state.width,
        'height': engine.player.state.height,
        'seconds': engine.position.inSeconds,
        'frameBytes': frame.length,
      });
      if (i == 0) {
        await runNativeSmokeCheck();
        report['nativeEngineConcurrent'] = true;
        await engine.player.seek(const Duration(seconds: 15));
        await engine.player.stream.position
            .firstWhere((p) => p.inSeconds >= 14)
            .timeout(const Duration(seconds: 20));
        report['seek'] = true;
      }
    }
    report.addAll({'passed': true, 'samples': samples, 'stage': 'complete'});
  } catch (error, stack) {
    report['error'] = switch (error) {
      V5SourceFailure() => '${error.stage}/${error.reason}',
      SdiSessionFailure() => error.stage,
      _ => error.runtimeType.toString(),
    };
    report['frames'] = stack.toString().split('\n').take(5).toList();
    rethrow;
  } finally {
    client.close();
    runApp(const SizedBox.shrink());
    await WidgetsBinding.instance.endOfFrame;
    await engine.dispose();
    await File(
      '${directory.path}/result.json',
    ).writeAsString(jsonEncode(report));
  }
}

// Test-only bridge. The helper is explicitly selected outside the project and
// its transient media URLs and keys never enter the acceptance report.
Future<List<MediaVariant>> _resolveProbe(String path, Episode episode) async {
  if (!Platform.isWindows ||
      !RegExp(r'^[a-zA-Z]:[/\\]').hasMatch(path) ||
      !await File(path).exists() ||
      !RegExp(r'^\d{10,24}$').hasMatch(episode.id)) {
    throw const FormatException('Invalid playback probe');
  }
  final process = await Process.start(path, [episode.id]);
  final errors = process.stderr.drain<void>();
  try {
    final output = await process.stdout
        .fold<List<int>>(<int>[], (bytes, chunk) {
          if (bytes.length + chunk.length > 65536) {
            throw const FormatException('Oversized playback probe response');
          }
          return bytes..addAll(chunk);
        })
        .timeout(const Duration(seconds: 30));
    if (await process.exitCode.timeout(const Duration(seconds: 3)) != 0) {
      throw StateError('Playback probe failed');
    }
    final rows = jsonDecode(utf8.decode(output)) as List<dynamic>;
    return rows
        .map((row) {
          final value = row as Map<String, dynamic>;
          final address = Uri.tryParse(value['url'] as String);
          final key = value['key'] as String?;
          if (address == null ||
              address.scheme != 'https' ||
              address.host.isEmpty ||
              address.userInfo.isNotEmpty ||
              (key != null && !RegExp(r'^[a-f0-9]{32}$').hasMatch(key))) {
            throw const FormatException('Invalid playback probe stream');
          }
          return MediaVariant(
            url: address.toString(),
            key: key,
            quality: value['quality'] as int,
            codec: value['codec'] as String,
            width: value['width'] as int,
            height: value['height'] as int,
          );
        })
        .toList(growable: false);
  } finally {
    process.kill();
    await errors;
  }
}
