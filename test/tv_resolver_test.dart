import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/tv_resolver.dart';
import 'package:hongguo_studio/data/v5_playback_signer.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('preload catalog rejects mismatched or incomplete episode lists', () {
    final drama = parsePreloadDrama({
      'code': 0,
      'data': {
        '9': {
          'video_data': {
            'series_id_str': '9',
            'series_title': '示例',
            'episode_cnt': 2,
            'video_list': [
              {'vid': '11', 'vid_index': 1},
              {'vid': '12', 'vid_index': 2},
            ],
          },
        },
      },
    }, '9');
    expect(drama.episodes.map((e) => e.number), [1, 2]);
    expect(drama.title, '示例');
    expect(drama.source, '预加载分集目录');

    expect(
      () => parsePreloadDrama({
        'code': 0,
        'data': {
          '9': {
            'video_data': {
              'series_id_str': '9',
              'episode_cnt': 1,
              'video_list': [
                {'vid': '11', 'vid_index': 1},
              ],
            },
          },
        },
      }, '8'),
      throwsFormatException,
    );
    expect(
      () => parsePreloadDrama({
        'code': 0,
        'data': {
          '9': {
            'has_more': true,
            'video_data': {
              'series_id_str': '9',
              'video_list': [
                {'vid': '11', 'vid_index': 1},
              ],
            },
          },
        },
      }, '9'),
      throwsFormatException,
    );
  });

  test('empty preload report names the path and hides identities', () async {
    final json =
        jsonDecode(
              await File(
                'assets/protocol/v5/playback-v5-constants.json',
              ).readAsString(),
            )
            as Map;
    final folder = await Directory.systemTemp.createTemp('catalog-trace-');
    final resolver = TvResolver(
      client: MockClient((request) async => http.Response('', 200)),
      signer: V5PlaybackSigner(V5Constants.fromJson(json)),
      directory: () async => folder,
    );
    try {
      await resolver.fetchDrama('7671966197985856536');
      fail('empty catalog should fail');
    } on StateError catch (error) {
      expect(error.message, contains('目录路径=v5预加载'));
      expect(error.message, contains('签名常量=内置 1.0.0'));
      expect(error.message, contains('HTTP 200'));
      expect(error.message, contains('正文0字节'));
      expect(error.message, contains('player 目录'));
      expect(error.message, isNot(contains('device_id')));
      expect(error.message, isNot(matches(RegExp(r'\b\d{16,}\b'))));
    } finally {
      resolver.close();
      await folder.delete(recursive: true);
    }
  });

  test('GPL v5 signer matches the synthetic official vectors', () async {
    final worker = File('assets/protocol/v5/tv_worker.cjs');
    expect(await worker.exists(), isTrue);
    final process = await Process.start('node', [worker.path]);
    final output = process.stdout.transform(utf8.decoder).join();
    process.stdin.add(
      utf8.encode(
        jsonEncode({
          'mode': 'self-test',
          'fixture': 'test/fixtures/signing-v5-official.json',
        }),
      ),
    );
    await process.stdin.close();
    final exit = await process.exitCode;
    final text = await output;
    expect(exit, 0, reason: text);
    expect(jsonDecode(text)['passed'], 4);
  });
}
