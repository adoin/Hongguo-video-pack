import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5_playback_signer.dart';

void main() {
  late V5PlaybackSigner signer;

  setUpAll(() async {
    final json =
        jsonDecode(
              await File(
                'assets/protocol/v5/playback-v5-constants.json',
              ).readAsString(),
            )
            as Map;
    signer = V5PlaybackSigner(
      V5Constants.fromJson(json),
      started: 1,
      nonce: 'fixed',
    );
  });

  test('official synthetic vectors match the published Node output', () async {
    final rows =
        jsonDecode(
              await File(
                'test/fixtures/signing-v5-official.json',
              ).readAsString(),
            )
            as List;
    const values = {
      'device_platform': 'android',
      'os': 'android',
      'ssmix': 'a',
      'cdid': 'synthetic',
      'channel': 'vivo_8662_64',
      'aid': '8662',
      'app_name': 'novelread',
      'version_code': '74332',
      'version_name': '7.4.3.32',
      'manifest_version_code': '74332',
      'update_version_code': '74332',
      'resolution': '1920*1080',
      'dpi': '280',
      'device_type': 'PGT-AN10',
      'device_brand': 'HONOR',
      'language': 'zh',
      'os_api': '31',
      'os_version': '12',
      'ac': 'wifi',
      'host_abi': 'arm64-v8a',
      'dragon_device_type': 'phone',
      'pv_player': '74332',
      'compliance_status': '0',
      'need_personal_recommend': '1',
      'player_so_load': '1',
      'is_android_pad_screen': '0',
      'rom_version': 'V417IR+release-keys',
      'iid': '456',
      'device_id': '123',
      'klink_egdi': 'synthetic+egdi',
      'video_id': '123',
      'video_id_type': '0',
      'device_level': '1',
      'need_all_video_definition': '1',
      'need_mp4_align': '0',
      'use_os_player': '0',
      'video_platform': '1024',
      'source': '0',
      'from_video_id': '',
    };
    final keys = [...values.keys, '_rticket'];
    for (final row in rows) {
      final item = row as Map;
      final signed = signer.signFixed(
        values: values,
        body: const [],
        stamp: item['stamp'] as int,
        keys: keys,
        words: const [0x80000000, 0x80000000, 0x80000000, 0x80000000],
        nonce: 'synthetic',
        started: 1800000000000,
        official: true,
        now: 1800000000000,
        launch: 110,
        pid: 11001,
      );
      expect(signed.query, item['query']);
      expect(signed.headers['X-Medusa'], item['medusa']);
      expect(signed.headers['X-Helios'], item['helios']);
    }
  });

  test('sign and signKeys match the Node signer for fixed inputs', () async {
    final cases = [
      {
        'name': 'detail keys',
        'values': {
          'ac': 'wifi',
          'aid': '8662',
          'app_name': 'novelread',
          'channel': 'update_64',
          'device_brand': 'Redmi',
          'device_id': '1234567890123456',
          'device_platform': 'android',
          'device_type': '25053RT47C',
          'dpi': '520',
          'iid': '6543210987654321',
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
        },
        'keys': [
          'ac',
          'aid',
          'app_name',
          'channel',
          'device_brand',
          'device_id',
          'device_platform',
          'device_type',
          'dpi',
          'iid',
          'language',
          'manifest_version_code',
          'os',
          'os_api',
          'os_version',
          'resolution',
          'ssmix',
          'update_version_code',
          'version_code',
          'version_name',
          '_rticket',
        ],
        'body': utf8.encode('{"series_id":"9","note":"a!b*c"}'),
        'stamp': 1700000000123,
        'official': false,
      },
      {
        'name': 'player sign',
        'values': {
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
          'iid': '2000000000000002',
          'cdid': '11111111-2222-4333-8444-555555555555',
          'device_id': '1000000000000001',
        },
        'body': List<int>.generate(180, (i) => i & 255),
        'stamp': 1800000000456,
        'official': false,
      },
      {
        'name': 'empty official',
        'values': {
          'aid': '8662',
          'device_id': '123',
          'device_type': 'PGT-AN10',
          'os_version': '12',
          'version_name': '7.4.3.32',
          'channel': 'vivo_8662_64',
          'device_brand': 'HONOR',
        },
        'body': <int>[],
        'stamp': 1800000000001,
        'official': true,
        'keys': [
          'aid',
          'channel',
          'device_brand',
          'device_id',
          'device_type',
          'os_version',
          'version_name',
          '_rticket',
        ],
      },
    ];
    const words = [0x11111111, 0x22222222, 0x80000000, 0x0000007f];
    for (final testCase in cases) {
      final values = Map<String, String>.from(testCase['values']! as Map);
      final body = List<int>.from(testCase['body']! as List);
      final keys = (testCase['keys'] as List?)?.cast<String>();
      final official = testCase['official']! as bool;
      final stamp = testCase['stamp']! as int;
      final dart = signer.signFixed(
        values: values,
        body: body,
        stamp: stamp,
        keys: keys,
        words: words,
        nonce: 'synthetic-nonce',
        started: 1800000000000,
        official: official,
        now: 1800000001111,
        launch: 110,
        pid: 11001,
      );
      final node = await _nodeFixed(
        values: values,
        body: body,
        stamp: stamp,
        keys: keys,
        words: words,
        official: official,
      );
      expect(dart.query, node['query'], reason: testCase['name'] as String);
      expect(dart.headers, node['headers'], reason: testCase['name'] as String);
    }
  });

  test('MyDouyin signKeys match the Node signer for fixed inputs', () async {
    const values = {
      'device_platform': 'android',
      'os': 'android',
      'ssmix': 'a',
      'cdid': '11111111-2222-4333-8444-555555555555',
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
      'iid': '2000000000000002',
      'device_id': '1000000000000001',
    };
    const keys = [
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
    final body = List<int>.generate(180, (i) => i & 255);
    const words = [0x91111111, 0xa2222222, 0xb0000000, 0x0000007f];
    final dart = signer.signFixed(
      values: values,
      body: body,
      stamp: 1800000000456,
      keys: keys,
      words: words,
      nonce: 'synthetic-nonce',
      started: 1800000000000,
      mydouyin: true,
      launch: 110,
      pid: 11001,
      ppid: 640,
      counter: 33,
    );
    final node = await _nodeFixed(
      values: values,
      body: body,
      stamp: 1800000000456,
      keys: keys,
      words: words,
      official: false,
      mydouyin: true,
      ppid: 640,
      counter: 33,
    );
    expect(dart.query, node['query']);
    expect(dart.headers, node['headers']);
  });
}

Future<Map<String, dynamic>> _nodeFixed({
  required Map<String, String> values,
  required List<int> body,
  required int stamp,
  required List<String>? keys,
  required List<int> words,
  required bool official,
  bool mydouyin = false,
  int? ppid,
  int? counter,
}) async {
  final process = await Process.start('node', [
    'assets/protocol/v5/tv_worker.cjs',
  ]);
  final output = process.stdout.transform(utf8.decoder).join();
  final errors = process.stderr.transform(utf8.decoder).join();
  process.stdin.add(
    utf8.encode(
      jsonEncode({
        'mode': 'fixed',
        'values': values,
        'body': base64Encode(body),
        'stamp': stamp,
        'keys': ?keys,
        'official': official,
        'mydouyin': mydouyin,
        'words': words,
        'nonce': 'synthetic-nonce',
        'started': 1800000000000,
        'now': 1800000001111,
        'launch': 110,
        'pid': 11001,
        'ppid': ppid,
        'counter': counter,
      }),
    ),
  );
  await process.stdin.close();
  final exit = await process.exitCode;
  final text = await output;
  final errorText = await errors;
  expect(exit, 0, reason: '$errorText\n$text');
  return Map<String, dynamic>.from(jsonDecode(text) as Map);
}
