import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/apk_materials.dart';
import 'package:hongguo_studio/data/v5/http_apk_materials.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

final _uri = Uri.parse(
  'https://official.example/app.apk?signature=synthetic-secret',
);
const _hosts = {'official.example'};
Matcher _failure(String reason) => isA<ApkMaterialDownloadException>().having(
  (error) => error.reason,
  'reason',
  reason,
);

void main() {
  test(
    'splits exact ranges, disables redirects, pins ETag and sends no credentials',
    () async {
      final payload = Uint8List.fromList(List.generate(20, (index) => index));
      final ranges = <String>[];
      final client = MockClient.streaming((request, _) async {
        ranges.add(request.headers['range']!);
        expect(request.followRedirects, false);
        expect(request.headers['accept-encoding'], 'identity');
        expect(request.headers.containsKey('cookie'), false);
        expect(request.headers.containsKey('authorization'), false);
        if (ranges.length > 1) expect(request.headers['if-match'], '"stable"');
        return _rangeResponse(request, payload, headers: {'etag': '"stable"'});
      });
      final source = HttpsApkRangeSource(
        uri: _uri,
        length: payload.length,
        allowedHosts: _hosts,
        client: client,
        chunkBytes: 4,
      );
      addTearDown(source.close);
      expect(await source.readRange(3, 10), payload.sublist(3, 13));
      expect(ranges, ['bytes=3-6', 'bytes=7-10', 'bytes=11-12']);
      expect(source.receivedBytes, 10);
      expect(source.requestCount, 3);
    },
  );

  for (final status in [200, 404, 416, 503]) {
    test(
      'rejects HTTP $status without accepting a whole APK response',
      () async {
        var cancelled = false;
        final body = StreamController<List<int>>(
          onCancel: () {
            cancelled = true;
          },
        );
        final client = MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            body.stream,
            status,
            headers: {'content-length': '153286579'},
          ),
        );
        final source = HttpsApkRangeSource(
          uri: _uri,
          length: 100,
          allowedHosts: _hosts,
          client: client,
        );
        addTearDown(source.close);
        await expectLater(
          source.readRange(0, 1),
          throwsA(_failure(status == 200 ? 'range_ignored' : 'range_status')),
        );
        expect(cancelled, true);
        expect(source.receivedBytes, 0);
        await body.close();
      },
    );
  }

  for (final range in [
    null,
    'bytes 1-2/10',
    'bytes 0-2/10',
    'bytes 0-1/11',
    'bytes 0-1/*',
    'bytes 0-1/10, 2-3/10',
  ]) {
    test('rejects missing or inconsistent Content-Range: $range', () async {
      final source = HttpsApkRangeSource(
        uri: _uri,
        length: 10,
        allowedHosts: _hosts,
        client: MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            Stream.value([1, 2]),
            206,
            headers: {'content-range': ?range},
          ),
        ),
      );
      addTearDown(source.close);
      await expectLater(
        source.readRange(0, 2),
        throwsA(_failure('content_range')),
      );
    });
  }

  test('rejects encoded responses and inconsistent Content-Length', () async {
    for (final extra in [
      <String, String>{'content-encoding': 'gzip'},
      <String, String>{'content-length': '3'},
    ]) {
      final source = HttpsApkRangeSource(
        uri: _uri,
        length: 10,
        allowedHosts: _hosts,
        client: MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            Stream.value([1, 2]),
            206,
            headers: {'content-range': 'bytes 0-1/10', ...extra},
          ),
        ),
      );
      await expectLater(
        source.readRange(0, 2),
        throwsA(
          _failure(
            extra.containsKey('content-encoding')
                ? 'content_encoding'
                : 'content_length',
          ),
        ),
      );
      source.close();
    }
  });

  for (final bytes in [
    [1],
    [1, 2, 3],
  ]) {
    test(
      'rejects ${bytes.length == 1 ? 'truncated' : 'oversized'} streaming body',
      () async {
        final source = HttpsApkRangeSource(
          uri: _uri,
          length: 10,
          allowedHosts: _hosts,
          client: MockClient.streaming(
            (_, _) async => http.StreamedResponse(
              Stream.value(bytes),
              206,
              headers: {'content-range': 'bytes 0-1/10'},
            ),
          ),
        );
        addTearDown(source.close);
        await expectLater(
          source.readRange(0, 2),
          throwsA(
            _failure(bytes.length == 1 ? 'body_truncated' : 'body_oversize'),
          ),
        );
      },
    );
  }

  test('requires the same strong validator across chunks', () async {
    var calls = 0;
    final bytes = Uint8List.fromList([1, 2, 3, 4]);
    final source = HttpsApkRangeSource(
      uri: _uri,
      length: 4,
      allowedHosts: _hosts,
      chunkBytes: 2,
      client: MockClient.streaming((request, _) async {
        calls++;
        return _rangeResponse(
          request,
          bytes,
          headers: {'etag': calls == 1 ? '"first"' : '"changed"'},
        );
      }),
    );
    addTearDown(source.close);
    await expectLater(
      source.readRange(0, 4),
      throwsA(_failure('object_changed')),
    );
    expect(calls, 2);
  });

  test('follows only exact explicitly allowed HTTPS redirect hosts', () async {
    final visited = <String>[];
    final source = HttpsApkRangeSource(
      uri: _uri,
      length: 2,
      allowedHosts: {..._hosts, 'cdn.example'},
      client: MockClient.streaming((request, _) async {
        visited.add(request.url.host);
        if (request.url.host == 'official.example') {
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {
              'location': 'https://cdn.example/fixed.apk?signed=synthetic',
            },
          );
        }
        return _rangeResponse(request, Uint8List.fromList([1, 2]));
      }),
    );
    addTearDown(source.close);
    expect(await source.readRange(0, 1), [1]);
    expect(await source.readRange(1, 1), [2]);
    expect(visited, ['official.example', 'cdn.example', 'cdn.example']);
  });

  for (final destination in [
    'https://official.example.evil.test/app.apk',
    'http://official.example/app.apk',
    'https://user@official.example/app.apk',
    'https://official.example:8443/app.apk',
  ]) {
    test(
      'rejects redirect trust/transport change: ${Uri.parse(destination).host}',
      () async {
        var calls = 0;
        final source = HttpsApkRangeSource(
          uri: _uri,
          length: 10,
          allowedHosts: _hosts,
          client: MockClient.streaming((_, _) async {
            calls++;
            return http.StreamedResponse(
              const Stream.empty(),
              302,
              headers: {'location': destination},
            );
          }),
        );
        addTearDown(source.close);
        await expectLater(
          source.readRange(0, 1),
          throwsA(_failure('untrusted_uri')),
        );
        expect(calls, 1);
      },
    );
  }

  test(
    'redirect loops and request/byte budgets stop before more requests',
    () async {
      var calls = 0;
      final loop = HttpsApkRangeSource(
        uri: _uri,
        length: 10,
        allowedHosts: _hosts,
        client: MockClient.streaming((request, _) async {
          calls++;
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': request.url.toString()},
          );
        }),
      );
      await expectLater(
        loop.readRange(0, 1),
        throwsA(_failure('redirect_loop')),
      );
      loop.close();
      expect(calls, 1);
      calls = 0;
      final budget = HttpsApkRangeSource(
        uri: _uri,
        length: 10,
        allowedHosts: _hosts,
        maxDownloadBytes: 2,
        client: MockClient.streaming((_, _) async {
          calls++;
          throw StateError('No request is allowed');
        }),
      );
      await expectLater(
        budget.readRange(0, 3),
        throwsA(_failure('byte_budget')),
      );
      budget.close();
      expect(calls, 0);
    },
  );

  test('request budget refuses an extra chunk', () async {
    var calls = 0;
    final source = HttpsApkRangeSource(
      uri: _uri,
      length: 4,
      allowedHosts: _hosts,
      chunkBytes: 2,
      maxRequests: 1,
      client: MockClient.streaming((request, _) async {
        calls++;
        return _rangeResponse(request, Uint8List.fromList([1, 2, 3, 4]));
      }),
    );
    addTearDown(source.close);
    await expectLater(
      source.readRange(0, 4),
      throwsA(_failure('request_budget')),
    );
    expect(calls, 1);
  });

  test('header timeout signals abort on the outstanding request', () async {
    final aborted = Completer<void>();
    final client = MockClient.streaming((request, _) {
      final response = Completer<http.StreamedResponse>();
      (request as http.Abortable).abortTrigger!.then((_) {
        aborted.complete();
        response.completeError(http.RequestAbortedException(request.url));
      });
      return response.future;
    });
    final source = HttpsApkRangeSource(
      uri: _uri,
      length: 10,
      allowedHosts: _hosts,
      client: client,
      requestTimeout: const Duration(milliseconds: 40),
    );
    addTearDown(source.close);
    await expectLater(source.readRange(0, 1), throwsA(_failure('timeout')));
    await aborted.future;
  });

  test(
    'total deadline includes time between read calls and sends no late request',
    () async {
      var calls = 0;
      final source = HttpsApkRangeSource(
        uri: _uri,
        length: 2,
        allowedHosts: _hosts,
        totalTimeout: const Duration(milliseconds: 100),
        client: MockClient.streaming((request, _) async {
          calls++;
          return _rangeResponse(request, Uint8List.fromList([1, 2]));
        }),
      );
      addTearDown(source.close);
      expect(await source.readRange(0, 1), [1]);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await expectLater(source.readRange(1, 1), throwsA(_failure('timeout')));
      expect(calls, 1);
    },
  );

  test('body timeout cancels the stream and request', () async {
    var cancelled = false, aborted = false;
    final body = StreamController<List<int>>(
      onCancel: () {
        cancelled = true;
      },
    );
    final client = MockClient.streaming((request, _) async {
      (request as http.Abortable).abortTrigger!.then((_) {
        aborted = true;
      });
      return http.StreamedResponse(
        body.stream,
        206,
        headers: {'content-range': 'bytes 0-1/10'},
      );
    });
    final source = HttpsApkRangeSource(
      uri: _uri,
      length: 10,
      allowedHosts: _hosts,
      client: client,
      requestTimeout: const Duration(milliseconds: 40),
    );
    addTearDown(source.close);
    await expectLater(source.readRange(0, 2), throwsA(_failure('timeout')));
    expect(cancelled, true);
    expect(aborted, true);
    await body.close();
  });

  test(
    'network errors and source representations redact signed URL parameters',
    () async {
      final download = OfficialApkDownload(uri: _uri, allowedHosts: _hosts);
      expect(download.toString(), isNot(contains('synthetic-secret')));
      final source = HttpsApkRangeSource(
        uri: _uri,
        length: 10,
        allowedHosts: _hosts,
        client: MockClient.streaming(
          (_, _) async => throw http.ClientException('failed $_uri', _uri),
        ),
      );
      addTearDown(source.close);
      try {
        await source.readRange(0, 1);
        fail('Expected transport failure');
      } on ApkMaterialDownloadException catch (error) {
        expect(error.reason, 'transport');
        expect(error.toString(), isNot(contains('synthetic-secret')));
        expect(error.toString(), isNot(contains('official.example')));
      }
    },
  );

  group('material store integration', () {
    late Directory root;
    setUp(() async {
      final parent = Directory(
        Platform.environment['HONGGUO_TEST_TEMP'] ??
            p.join(Directory.current.path, 'build', 'v5-material-tests'),
      );
      await parent.create(recursive: true);
      root = await parent.createTemp('http-case-');
    });
    tearDown(() async => root.delete(recursive: true));

    test(
      'downloads verified entries once and then opens offline from cache',
      () async {
        final fixture = _fixture();
        var calls = 0;
        final client = MockClient.streaming((request, _) async {
          calls++;
          return _rangeResponse(request, fixture.$1);
        });
        final materials = await loadVerifiedApkMaterials(
          cacheDirectory: root,
          profile: fixture.$2,
          download: OfficialApkDownload(
            uri: _uri,
            allowedHosts: _hosts,
            profile: fixture.$2,
          ),
          client: client,
        );
        expect(
          utf8.decode(await materials.readBootstrapDex()),
          'synthetic-bootstrap',
        );
        final initialCalls = calls;
        expect(initialCalls, greaterThan(0));
        final offline = await loadVerifiedApkMaterials(
          cacheDirectory: root,
          profile: fixture.$2,
          client: client,
        );
        expect(
          utf8.decode(await offline.readNativeLibrary()),
          'synthetic-native',
        );
        expect(calls, initialCalls);
      },
    );

    test(
      'explicit local APK imports without any network configuration',
      () async {
        final fixture = _fixture();
        final apk = await File(
          p.join(root.path, 'fixture.apk'),
        ).writeAsBytes(fixture.$1);
        final result = await loadVerifiedApkMaterials(
          cacheDirectory: Directory(p.join(root.path, 'cache')),
          profile: fixture.$2,
          localApk: apk,
        );
        expect(utf8.decode(await result.readSdkDex()), 'synthetic-sdk');
      },
    );

    test(
      'missing trusted source remains explicit and publishes no cache',
      () async {
        await expectLater(
          loadVerifiedApkMaterials(cacheDirectory: root),
          throwsA(_failure('verified_source_required')),
        );
        expect(await root.list().toList(), isEmpty);
      },
    );

    test(
      'tampered remote entry fails its SHA-256 and leaves no partial cache',
      () async {
        final fixture = _fixture();
        final bytes = Uint8List.fromList(fixture.$1);
        final text = latin1.decode(bytes);
        bytes[text.indexOf('synthetic-native')] ^= 1;
        final download = OfficialApkDownload(
          uri: _uri,
          allowedHosts: _hosts,
          profile: fixture.$2,
        );
        await expectLater(
          loadVerifiedApkMaterials(
            cacheDirectory: root,
            profile: fixture.$2,
            download: download,
            client: MockClient.streaming(
              (request, _) async => _rangeResponse(request, bytes),
            ),
          ),
          throwsFormatException,
        );
        expect(await root.list().toList(), isEmpty);
      },
    );

    test(
      'different source version is rejected before making a request',
      () async {
        final fixture = _fixture();
        final wrong = OfficialApkProfile(
          versionName: 'different',
          size: fixture.$2.size,
          sha256: fixture.$2.sha256,
          entries: fixture.$2.entries,
        );
        await expectLater(
          loadVerifiedApkMaterials(
            cacheDirectory: root,
            profile: fixture.$2,
            download: OfficialApkDownload(
              uri: _uri,
              allowedHosts: _hosts,
              profile: wrong,
            ),
          ),
          throwsA(_failure('profile_mismatch')),
        );
      },
    );
  });
}

http.StreamedResponse _rangeResponse(
  http.BaseRequest request,
  Uint8List bytes, {
  Map<String, String> headers = const {},
}) {
  final match = RegExp(
    r'^bytes=(\d+)-(\d+)$',
  ).firstMatch(request.headers['range']!)!;
  final start = int.parse(match[1]!), end = int.parse(match[2]!);
  return http.StreamedResponse(
    Stream.value(bytes.sublist(start, end + 1)),
    206,
    headers: {
      'content-range': 'bytes $start-$end/${bytes.length}',
      'content-length': '${end - start + 1}',
      ...headers,
    },
  );
}

(Uint8List, OfficialApkProfile) _fixture() {
  final bytes = base64.decode(_zip);
  final contents = {
    'lib/arm64-v8a/sdk.so': 'synthetic-native',
    'sdk.dex': 'synthetic-sdk',
    'bootstrap.dex': 'synthetic-bootstrap',
  };
  final names = contents.keys.toList();
  return (
    bytes,
    OfficialApkProfile(
      versionName: 'synthetic-test',
      size: bytes.length,
      sha256: sha256.convert(bytes).toString(),
      entries: {
        for (var i = 0; i < 3; i++)
          ApkMaterial.values[i]: ApkEntryPin(
            names[i],
            contents[names[i]]!.length,
            sha256.convert(utf8.encode(contents[names[i]]!)).toString(),
          ),
      },
    ),
  );
}

// Synthetic stored ZIP generated by Python's standard zipfile, no official data.
const _zip =
    'UEsDBBQAAAAAAAAAIQBHPMvWEAAAABAAAAAUAAAAbGliL2FybTY0LXY4YS9zZGsuc29zeW50aGV0aWMtbmF0aXZlUEsDBBQAAAAAAAAAIQC86EkFDQAAAA0AAAAHAAAAc2RrLmRleHN5bnRoZXRpYy1zZGtQSwMEFAAAAAAAAAAhAH8wLYcTAAAAEwAAAA0AAABib290c3RyYXAuZGV4c3ludGhldGljLWJvb3RzdHJhcFBLAQIUABQAAAAAAAAAIQBHPMvWEAAAABAAAAAUAAAAAAAAAAAAAACAAQAAAABsaWIvYXJtNjQtdjhhL3Nkay5zb1BLAQIUABQAAAAAAAAAIQC86EkFDQAAAA0AAAAHAAAAAAAAAAAAAACAAUIAAABzZGsuZGV4UEsBAhQAFAAAAAAAAAAhAH8wLYcTAAAAEwAAAA0AAAAAAAAAAAAAAIABdAAAAGJvb3RzdHJhcC5kZXhQSwUGAAAAAAMAAwCyAAAAsgAAAAAA';
