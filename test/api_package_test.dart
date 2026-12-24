import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/api_package.dart';
import 'package:hongguo_studio/data/discovery_client.dart';
import 'package:hongguo_studio/data/hongguo_client.dart';
import 'package:hongguo_studio/domain/discovery.dart';
import 'package:hongguo_studio/data/v5_playback_signer.dart';
import 'package:hongguo_studio/services/api_packages.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Uint8List packageBytes(String version, {String path = '/api/search/v2'}) =>
    Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'schema': 1,
          'version': version,
          'search': {
            ...ApiPackage.bundled.search,
            'path': path,
            'keyword': 'q',
            'items': 'entries',
          },
          'recommendations': ApiPackage.bundled.recommendations,
          'playback': ['openhongguo', 'legacy'],
        }),
      ),
    );

ApiPackageDownload download(String version, {String? digest}) {
  final bytes = packageBytes(version);
  return (
    version: version,
    digest: digest ?? 'sha256:${sha256.convert(bytes)}',
    bytes: bytes,
  );
}

void main() {
  Map<String, dynamic> policyPackage() => {
    ...jsonDecode(utf8.decode(packageBytes('2.1.0'))) as Map<String, dynamic>,
    'schema': 4,
    'theater': {'channel': '找剧'},
    'catalog': {
      'search': ['openhongguo'],
      'recommendations': ['openhongguo', 'web'],
      'timeoutSeconds': 10,
      'pageSize': 12,
    },
  };

  ApiPackage decodeRules(Map<String, dynamic> rules) =>
      ApiPackage.decode(Uint8List.fromList(utf8.encode(jsonEncode(rules))));

  test('directory policy controls order, fallback and disabling a source', () async {
    final rules = policyPackage();
    expect(decodeRules(rules).directorySources, defaultDirectorySources);
    rules['schema'] = 5;
    rules['directorySources'] = ['webPlayer', 'webDetail'];
    var current = decodeRules(rules);
    final paths = <String>[];
    final client = HongguoClient(
      apiPackage: () => current,
      client: MockClient((request) async {
        paths.add(request.url.path);
        final detail = request.url.path == '/detail';
        return http.Response('window._ROUTER_DATA=${jsonEncode({
          'loaderData': {
            'player_page': {
              'seriesDetail': {
                'series_id': '123',
                'series_name': 'Sample',
                'episode_cnt': 2,
                'vid_list': ['11', if (detail) '12'],
              },
            },
          },
        })};', 200);
      }),
    );
    addTearDown(client.close);
    expect((await client.fetchDrama('123')).episodes.length, 2);
    expect(paths, ['/player/123', '/detail']);
    paths.clear();
    rules['directorySources'] = ['webPlayer'];
    current = decodeRules(rules);
    await expectLater(client.fetchDrama('123'), throwsStateError);
    expect(paths, ['/player/123']);
    for (final bad in [[], ['player', 'player'], ['https://other.example']]) {
      rules['directorySources'] = bad;
      expect(() => decodeRules(rules), throwsFormatException);
    }
  });

  test('catalog policy is bounded and pinned through pagination', () async {
    final rules = policyPackage();
    var current = decodeRules(rules);
    final client = DiscoveryClient(
      apiPackage: () => current,
      client: MockClient((_) async => http.Response('', 403)),
      catalogSearch: (_, cursor, page, size) async {
        expect(size, 12);
        return DiscoveryPage([
          DramaSummary(id: '$page', title: 'Drama $page'),
        ], cursor: 'next$page');
      },
      catalogRecommendations: (_) async => const [
        DramaSummary(id: '1', title: 'Current'),
        DramaSummary(id: '2', title: 'Other'),
        DramaSummary(id: '2', title: 'Other'),
      ],
    );
    addTearDown(client.close);
    expect((await client.recommendations('1')).single.id, '2');
    await client.search('Drama');
    rules['catalog']['search'] = ['web'];
    current = decodeRules(rules);
    expect((await client.search('Drama', page: 2)).items.single.id, '2');
    await expectLater(client.search('Drama'), throwsStateError);
    for (final bad in [
      [],
      ['web', 'web'],
      ['unknown'],
    ]) {
      rules['catalog']['search'] = bad;
      expect(() => decodeRules(rules), throwsFormatException);
    }
    rules['catalog']['search'] = ['web'];
    rules['catalog']['pageSize'] = 51;
    expect(() => decodeRules(rules), throwsFormatException);
  });

  test(
    'dual feed selects verified catalog package and falls back on corruption',
    () async {
      final old = packageBytes('2.1.0');
      final current = utf8.encode(jsonEncode(policyPackage()));
      Map<String, dynamic> feed(List<int> bytes) => {
        'version': '2.1.0',
        'digest': 'sha256:${sha256.convert(bytes)}',
        'body': base64Encode(bytes),
      };
      final source = MockClient(
        (request) async => http.Response(
          jsonEncode({
            ...feed(old),
            'catalogPackage': {
              ...feed(current),
              if (request.url.host == 'first.example') 'digest': 'bad',
            },
          }),
          200,
        ),
      );
      addTearDown(source.close);
      final result = await fetchStaticApiPackage(source, [
        'https://first.example/feed.json',
        'https://second.example/feed.json',
      ], '1.1.1');
      expect(ApiPackage.decode(result!.bytes).catalog.pageSize, 12);
    },
  );

  test(
    'invalid primary feed falls back to the second fixed HTTPS host',
    () async {
      final valid = download('1.0.0');
      final hosts = <String>[];
      final source = MockClient((request) async {
        hosts.add(request.url.host);
        expect(request.followRedirects, false);
        return http.Response(
          jsonEncode({
            'version': valid.version,
            'digest': hosts.length == 1 ? 'corrupted' : valid.digest,
            'body': base64Encode(valid.bytes),
          }),
          200,
        );
      });
      addTearDown(source.close);
      final result = await fetchStaticApiPackage(source, [
        'https://edge.example/feed.json',
        'https://vps.example/feed.json',
      ], '0.0.0');
      expect(result?.version, '1.0.0');
      expect(hosts, ['edge.example', 'vps.example']);
    },
  );

  test('package cannot choose a different web origin or a traversal path', () {
    for (final path in [
      'https://other.example/api',
      '//localhost/search',
      '/api/../x',
      '/api/%2E%2E',
    ]) {
      expect(
        () => ApiPackage.decode(packageBytes('1.0.0', path: path)),
        throwsFormatException,
      );
    }
    final rules = ApiPackage.decode(packageBytes('1.0.0'));
    final url = rules.searchUri('a&device_id=1', 2);
    expect(url.host, ApiPackage.webHost);
    expect(url.queryParameters, {
      'aid': '8662',
      'q': 'a&device_id=1',
      'page': '2',
    });
  });

  test(
    'verified package controls real web request construction and list parsing',
    () async {
      final rules = ApiPackage.decode(packageBytes('1.0.0'));
      final client = DiscoveryClient(
        apiPackage: () => rules,
        client: MockClient((request) async {
          expect(request.url.path, '/api/search/v2');
          expect(request.url.queryParameters['q'], '重生');
          expect(request.followRedirects, false);
          return http.Response(
            jsonEncode({
              'entries': [],
              'pageNum': 1,
              'totalPages': 1,
              'totalCount': 0,
            }),
            200,
          );
        }),
      );
      addTearDown(client.close);
      final result = await client.search('重生');
      expect(result.page, 1);
      expect(result.total, 0);
    },
  );

  test(
    'rejects wrong checksum and rollback, then starts offline with last verified rules',
    () async {
      final parent = Directory(
        Platform.environment['HONGPUTAO_TEST_TEMP'] ??
            Directory.systemTemp.path,
      );
      final folder = await parent.createTemp('api-package-');
      final file = File('${folder.path}/verified.json');
      addTearDown(() async {
        if (await file.exists()) await file.delete();
        await folder.delete();
      });
      var next = download('1.0.0');
      final store = ApiPackages(
        cache: () async => file,
        fetch: (_) async => next,
      );
      await store.initialize();
      expect(store.current.version, '0.0.0');
      await store.refresh();
      expect(store.current.version, '1.0.0');

      next = download('1.0.1', digest: 'incorrect');
      await store.refresh();
      expect(store.current.version, '1.0.0');
      next = download('0.9.0');
      await store.refresh();
      expect(store.current.version, '1.0.0');

      final restarted = ApiPackages(
        cache: () async => file,
        fetch: (_) async => throw const SocketException('offline'),
      );
      await restarted.initialize();
      expect(restarted.current.version, '1.0.0');
      await restarted.refresh();
      expect(restarted.current.version, '1.0.0');
    },
  );

  test(
    'a package update does not switch endpoints during pagination',
    () async {
      var rules = ApiPackage.decode(packageBytes('1.0.0'));
      final paths = <String>[];
      final discovery = DiscoveryClient(
        apiPackage: () => rules,
        client: MockClient((request) async {
          paths.add(request.url.path);
          return http.Response(
            jsonEncode({
              'entries': [],
              'pageNum':
                  int.tryParse(request.url.queryParameters['page'] ?? '') ?? 1,
              'totalPages': 2,
              'totalCount': 0,
            }),
            200,
          );
        }),
      );
      addTearDown(discovery.close);
      await discovery.search('重生');
      rules = ApiPackage.decode(packageBytes('1.0.1', path: '/api/search/v3'));
      await discovery.search('重生', page: 2);
      await discovery.search('重生');
      expect(paths, ['/api/search/v2', '/api/search/v2', '/api/search/v3']);
    },
  );

  test('bundled resolver version matches the asset label', () async {
    final label = (await File(
      'assets/protocol/v5/resolver-version.txt',
    ).readAsString()).trim();
    expect(label, ResolverMaterial.bundledVersion);
  });

  test('schema 3 resolver verifies, and a bad digest does not decode', () async {
    final constants = await File(
      'assets/protocol/v5/playback-v5-constants.json',
    ).readAsBytes();
    final package = ApiPackage.decode(
      resolverPackage('1.1.0', constants: constants),
    );
    expect(package.version, '0.0.0');
    expect(package.resolver!.version, '1.1.0');
    expect(package.resolver!.bytes, constants);
    V5Constants.fromJson(package.resolver!.constants);

    expect(
      () => ApiPackage.decode(
        resolverPackage(
          '1.1.0',
          constants: constants,
          digest: 'sha256:${'ab' * 32}',
        ),
      ),
      throwsFormatException,
    );
    final schema1 = utf8.encode(
      jsonEncode({
        'schema': 1,
        'version': '1.0.0',
        'search': {
          ...ApiPackage.bundled.search,
          'path': '/api/search/v2',
          'keyword': 'q',
          'items': 'entries',
        },
        'recommendations': ApiPackage.bundled.recommendations,
        'playback': ['openhongguo'],
        'resolver': {'schema': 1},
      }),
    );
    expect(
      () => ApiPackage.decode(Uint8List.fromList(schema1)),
      throwsFormatException,
    );
  });

  test(
    'a bad or older remote resolver keeps the last good copy, and schema 1 does not erase it',
    () async {
      final parent = Directory(
        Platform.environment['HONGPUTAO_TEST_TEMP'] ??
            Directory.systemTemp.path,
      );
      final folder = await parent.createTemp('resolver-cache-');
      final file = File('${folder.path}/verified.json');
      addTearDown(() async {
        if (await file.exists()) await file.delete();
        await folder.delete(recursive: true);
      });
      final constants = await File(
        'assets/protocol/v5/playback-v5-constants.json',
      ).readAsBytes();
      ResolverMaterial? remote = resolverMaterial('1.2.0', constants);
      var failRemote = false;
      ApiPackageDownload? rules = download('1.4.0');
      final store = ApiPackages(
        cache: () async => file,
        fetch: (_) async => rules,
        fetchResolver: () async {
          if (failRemote) throw const FormatException('bad resolver');
          return remote;
        },
      );
      await store.refresh();
      expect(store.current.version, '1.4.0');
      expect(store.resolver!.version, '1.2.0');
      expect(store.resolverLabel, '远程 1.2.0');

      failRemote = true;
      await store.refresh();
      expect(store.resolver!.version, '1.2.0');

      failRemote = false;
      remote = resolverMaterial('1.0.1', constants);
      await store.refresh();
      expect(store.resolver!.version, '1.2.0');

      remote = resolverMaterial('1.0.0', constants);
      rules = download('1.4.1');
      await store.refresh();
      expect(store.current.version, '1.4.1');
      expect(store.resolver!.version, '1.2.0');

      remote = null;
      rules = download('1.4.2');
      await store.refresh();
      expect(store.current.version, '1.4.2');
      expect(store.resolver!.version, '1.2.0');

      final restarted = ApiPackages(
        cache: () async => file,
        fetch: (_) async => null,
        fetchResolver: () async => throw const SocketException('offline'),
      );
      await restarted.initialize();
      expect(restarted.current.version, '1.4.2');
      expect(restarted.resolver!.version, '1.2.0');
      expect(restarted.resolver!.bytes, constants);
    },
  );

  test('resolver feeds skip a bad copy and ignore schema 1', () async {
    final constants = await File(
      'assets/protocol/v5/playback-v5-constants.json',
    ).readAsBytes();
    final good = resolverPackage('1.3.0', constants: constants);
    final older = resolverPackage('1.2.0', constants: constants);
    final client = MockClient((request) async {
      expect(request.followRedirects, false);
      if (request.url.host == 'bad.example') {
        return http.Response(
          jsonEncode({
            'version': '0.0.0',
            'digest': 'sha256:${'00' * 32}',
            'body': base64Encode(good),
          }),
          200,
        );
      }
      if (request.url.host == 'rules.example') {
        final bytes = packageBytes('2.0.0');
        return http.Response(
          jsonEncode({
            'version': '2.0.0',
            'digest': 'sha256:${sha256.convert(bytes)}',
            'body': base64Encode(bytes),
          }),
          200,
        );
      }
      final bytes = request.url.host == 'old.example' ? older : good;
      return http.Response(
        jsonEncode({
          'version': '0.0.0',
          'digest': 'sha256:${sha256.convert(bytes)}',
          'body': base64Encode(bytes),
        }),
        200,
      );
    });
    addTearDown(client.close);
    final found = await scanResolverFeeds(client, [
      'https://bad.example/feed.json',
      'https://rules.example/feed.json',
      'https://good.example/feed.json',
    ]);
    expect(found!.version, '1.3.0');
    final ranked = await scanResolverFeeds(client, [
      'https://old.example/feed.json',
      'https://good.example/feed.json',
    ]);
    expect(ranked!.version, '1.3.0');
  });

  test('pack script feed matches the bundled constants byte for byte', () async {
    final result = await Process.run('python3', [
      'scripts/pack_v5_resolver.py',
      '--stdout',
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final feed = jsonDecode(result.stdout as String) as Map<String, dynamic>;
    final bytes = base64Decode(feed['body'] as String);
    expect(feed['digest'], 'sha256:${sha256.convert(bytes)}');
    expect(feed['version'], '0.0.0');
    final package = ApiPackage.decode(bytes);
    expect(package.version, '0.0.0');
    expect(package.playback, [PlaybackProvider.openhongguo]);
    expect(package.resolver!.version, ResolverMaterial.bundledVersion);
    expect(
      package.resolver!.bytes,
      await File('assets/protocol/v5/playback-v5-constants.json').readAsBytes(),
    );
    V5Constants.fromJson(package.resolver!.constants);
  });
}

Uint8List resolverPackage(
  String version, {
  required Uint8List constants,
  String? digest,
}) => Uint8List.fromList(
  utf8.encode(
    jsonEncode({
      'schema': 3,
      'version': '0.0.0',
      'search': ApiPackage.bundled.search,
      'recommendations': ApiPackage.bundled.recommendations,
      'playback': ['openhongguo'],
      'theater': {'channel': '找剧'},
      'resolver': {
        'schema': 1,
        'version': version,
        'digest': digest ?? 'sha256:${sha256.convert(constants)}',
        'body': base64Encode(constants),
      },
    }),
  ),
);

ResolverMaterial resolverMaterial(String version, Uint8List constants) {
  final digest = 'sha256:${sha256.convert(constants)}';
  final material = ResolverMaterial.decode({
    'schema': 1,
    'version': version,
    'digest': digest,
    'body': base64Encode(constants),
  });
  ResolverMaterial.verifyDigest(material, digest);
  return material;
}
