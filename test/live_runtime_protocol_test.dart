import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;
import 'package:hongguo_studio/data/hongguo_client.dart';
import 'package:hongguo_studio/data/official_runtime_session.dart';
import 'package:hongguo_studio/data/visitor_identity.dart';
import 'support/cli_signer.dart';

void main() {
  test(
    'independent official runtime flow resolves and decodes uncached episodes',
    () async {
      final base = Platform.isWindows
          ? Directory('D:/tmp/hongputao-runtime-tests')
          : Directory.systemTemp;
      await base.create(recursive: true);
      final folder = await base.createTemp('live-');
      final transport = RegistrationSessionClient(http.Client());
      final identities = VisitorIdentityStore(
        client: transport,
        runtimeProfile: true,
        registrationHost: 'log5-applog-lf.fqnovel.com',
        file: () async => File('${folder.path}/visitor.json'),
      );
      final runtime = OfficialRuntimeSession(
        identities: identities,
        signer: CliSigner(),
        client: transport,
        cacheFile: File('${folder.path}/settings.json'),
        onStage: (stage, result) => debugPrint('$stage: $result'),
      );
      final client = HongguoClient(runtime: runtime);
      try {
        final drama = await client.fetchDrama('7697459724635098174');
        for (final index in [0, 3]) {
          final variants = await client.fetchVariants(
            drama.episodes[index],
            seriesId: drama.id,
          );
          final media = variants.first;
          final ffmpeg = Platform.environment['HONGGUO_FFMPEG'];
          expect(
            ffmpeg,
            isNotNull,
            reason: 'Choose a decoder to prove actual media playback',
          );
          final process = await Process.start(ffmpeg!, [
            '-hide_banner',
            '-loglevel',
            'error',
            '-nostdin',
            '-rw_timeout',
            '15000000',
            '-threads',
            '2',
            if (media.key != null) ...['-decryption_key', media.key!],
            '-i',
            media.url,
            '-t',
            '2',
            '-map',
            '0:v:0',
            '-threads',
            '2',
            '-progress',
            'pipe:1',
            '-f',
            'null',
            '-',
          ]);
          double seconds = 0;
          final output = process.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .listen((line) {
                if (line.startsWith('out_time_us=')) {
                  seconds =
                      (double.tryParse(line.split('=').last) ?? 0) / 1000000;
                }
              });
          final errors = process.stderr.drain<void>();
          final code = await process.exitCode.timeout(
            const Duration(seconds: 40),
            onTimeout: () {
              process.kill();
              return -1;
            },
          );
          await output.cancel();
          await errors;
          expect(code, 0);
          expect(seconds, greaterThanOrEqualTo(2));
          debugPrint(
            'episode ${index + 1}: ${media.quality}p decoded $seconds seconds',
          );
        }
      } finally {
        client.close();
        transport.close();
        await folder.delete(recursive: true);
      }
    },
    skip: Platform.environment['HONGGUO_RUNTIME_LIVE_TEST'] != '1',
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
