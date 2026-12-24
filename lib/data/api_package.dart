import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

enum PlaybackProvider { openhongguo, legacy }

enum CatalogProvider { legacy, openhongguo, web }

enum DirectorySource { player, preload, legacy, webDetail, webPlayer }

const defaultDirectorySources = [
  DirectorySource.player,
  DirectorySource.preload,
  DirectorySource.legacy,
  DirectorySource.webDetail,
  DirectorySource.webPlayer,
];

List<DirectorySource> _directorySources(Object? raw) {
  if (raw is! List || raw.isEmpty || raw.length > DirectorySource.values.length) {
    throw const FormatException('Invalid directory sources');
  }
  final known = DirectorySource.values.asNameMap();
  final result = <DirectorySource>{};
  for (final name in raw) {
    final source = known[name];
    if (source == null || !result.add(source)) {
      throw const FormatException('Unknown or duplicate directory source');
    }
  }
  return List.unmodifiable(result);
}

final class CatalogPolicy {
  const CatalogPolicy({
    this.search = const [
      CatalogProvider.legacy,
      CatalogProvider.openhongguo,
      CatalogProvider.web,
    ],
    this.recommendations = const [
      CatalogProvider.openhongguo,
      CatalogProvider.web,
    ],
    this.timeout = const Duration(seconds: 15),
    this.pageSize = 20,
  });

  final List<CatalogProvider> search, recommendations;
  final Duration timeout;
  final int pageSize;

  factory CatalogPolicy.decode(Object? raw) {
    final data = ApiPackage._section(raw, {
      'search',
      'recommendations',
      'timeoutSeconds',
      'pageSize',
    });
    List<CatalogProvider> providers(String name) {
      final list = data[name];
      if (list is! List || list.isEmpty) {
        throw const FormatException('Missing catalog providers');
      }
      final result = <CatalogProvider>[];
      for (final item in list) {
        final source = switch (item) {
          'legacy' when name == 'search' => CatalogProvider.legacy,
          'openhongguo' => CatalogProvider.openhongguo,
          'web' => CatalogProvider.web,
          _ => throw const FormatException('Invalid catalog provider'),
        };
        if (result.contains(source)) {
          throw const FormatException('Duplicate catalog provider');
        }
        result.add(source);
      }
      return List.unmodifiable(result);
    }

    final seconds = data['timeoutSeconds'];
    final size = data['pageSize'];
    if (seconds is! int ||
        seconds < 3 ||
        seconds > 30 ||
        size is! int ||
        size < 1 ||
        size > 50) {
      throw const FormatException('Invalid catalog limits');
    }
    return CatalogPolicy(
      search: providers('search'),
      recommendations: providers('recommendations'),
      timeout: Duration(seconds: seconds),
      pageSize: size,
    );
  }
}

/// Versioned playback-constant document carried inside an API package.
///
/// The bytes are the canonical `playback-v5-constants.json` payload. The
/// digest matches the feed's sha256 check. A document that fails validation
/// is never applied.
final class ResolverMaterial {
  ResolverMaterial(this.version, this.bytes);

  static const bundledVersion = '1.0.0';
  static const maxBytes = 64 * 1024;

  final String version;
  final Uint8List bytes;

  Map<String, dynamic> get constants {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid resolver constants');
    }
    return decoded;
  }

  static ResolverMaterial decode(Object? value) {
    if (value is! Map ||
        value.length != 4 ||
        value['schema'] != 1 ||
        value['version'] is! String ||
        value['digest'] is! String ||
        value['body'] is! String ||
        !ApiPackage.isVersion(value['version'] as String)) {
      throw const FormatException('Invalid resolver material');
    }
    Uint8List bytes;
    try {
      bytes = base64Decode(value['body'] as String);
    } on FormatException {
      throw const FormatException('Invalid resolver material');
    }
    final digest = value['digest'] as String;
    if (bytes.isEmpty ||
        bytes.length > maxBytes ||
        !_sha256Digest.hasMatch(digest)) {
      throw const FormatException('Invalid resolver material');
    }
    // Digest is checked by the caller with sha256 of [bytes]. Decode only
    // checks shape here so tests can supply the digest independently.
    _validateConstants(bytes);
    return ResolverMaterial(value['version'] as String, bytes);
  }

  static void verifyDigest(ResolverMaterial material, String digest) {
    if (digest != 'sha256:${sha256.convert(material.bytes)}') {
      throw const FormatException('Invalid resolver digest');
    }
  }
}

final _sha256Digest = RegExp(r'^sha256:[a-f0-9]{64}$');
final _hex = RegExp(r'^[a-fA-F0-9]+$');

/// A versioned data package. It cannot introduce code, origins or HTTP methods.
final class ApiPackage {
  ApiPackage._(
    this.version,
    this.search,
    this.recommendations,
    this.playback,
    this.theaterChannel,
    this.resolver,
    this.catalog,
    this.directorySources,
  );

  /// Room for a schema 3 document: rule fields plus the base64 constants.
  static const maxBytes = 96 * 1024;
  static const webHost = 'hongguoduanju.com';
  static final _version = RegExp(
    r'^(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$',
  );
  static final _path = RegExp(r'^(?:/[a-zA-Z0-9_-]+)+/?$');
  static final _field = RegExp(r'^[a-zA-Z_][a-zA-Z0-9_]{0,31}$');

  final String version;
  final Map<String, String> search, recommendations;
  final List<PlaybackProvider> playback;
  final String theaterChannel;
  final ResolverMaterial? resolver;
  final CatalogPolicy catalog;
  final List<DirectorySource> directorySources;
  static const theaterChannels = {'找剧', '首页真人剧', '首页漫剧'};

  static final bundled = ApiPackage._(
    '0.0.0',
    const {
      'path': '/api/search/result',
      'keyword': 'query',
      'page': 'page',
      'items': 'searchList',
      'currentPage': 'pageNum',
      'totalPages': 'totalPages',
      'total': 'totalCount',
    },
    const {
      'path': '/detail',
      'series': 'series_id',
      'group': 'recommendationGroups',
      'items': 'related_list',
    },
    const [PlaybackProvider.openhongguo],
    '找剧',
    null,
    const CatalogPolicy(),
    defaultDirectorySources,
  );

  factory ApiPackage.decode(Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > maxBytes) {
      throw const FormatException('Invalid API package size');
    }
    final decoded = jsonDecode(utf8.decode(bytes));
    final schema = decoded is Map ? decoded['schema'] : null;
    final data = _section(decoded, {
      'schema',
      'version',
      'search',
      'recommendations',
      'playback',
      if (schema != 1) 'theater',
      if (schema == 3) 'resolver',
      if (schema == 4 || schema == 5) 'catalog',
      if (schema == 5) 'directorySources',
    });
    final version = data['version'];
    if (data['schema'] is! int ||
        !const {1, 2, 3, 4, 5}.contains(schema) ||
        version is! String ||
        !_version.hasMatch(version)) {
      throw const FormatException('Unsupported API package version');
    }
    final search = _rules(data['search'], {
      'path',
      'keyword',
      'page',
      'items',
      'currentPage',
      'totalPages',
      'total',
    });
    final related = _rules(data['recommendations'], {
      'path',
      'series',
      'group',
      'items',
    });
    if (search['keyword'] == search['page'] ||
        search['keyword'] == 'aid' ||
        search['page'] == 'aid') {
      throw const FormatException('Conflicting search query fields');
    }
    final raw = data['playback'];
    if (raw is! List ||
        raw.isEmpty ||
        raw.length > PlaybackProvider.values.length) {
      throw const FormatException('Invalid playback rules');
    }
    final playback = <PlaybackProvider>[];
    for (final value in raw) {
      final provider = switch (value) {
        'openhongguo' => PlaybackProvider.openhongguo,
        'legacy' => PlaybackProvider.legacy,
        _ => throw const FormatException('Unsupported playback provider'),
      };
      if (playback.contains(provider)) {
        throw const FormatException('Duplicate playback provider');
      }
      playback.add(provider);
    }
    final channel = schema == 1
        ? '找剧'
        : _section(data['theater'], {'channel'})['channel'];
    if (channel is! String || !theaterChannels.contains(channel)) {
      throw const FormatException('Unsupported theater channel');
    }
    final resolver = schema == 3
        ? ResolverMaterial.decode(data['resolver'])
        : null;
    if (resolver != null) {
      ResolverMaterial.verifyDigest(
        resolver,
        (data['resolver'] as Map)['digest'] as String,
      );
    }
    return ApiPackage._(
      version,
      search,
      related,
      List.unmodifiable(playback),
      channel,
      resolver,
      schema == 4 || schema == 5
          ? CatalogPolicy.decode(data['catalog'])
          : const CatalogPolicy(),
      schema == 5 ? _directorySources(data['directorySources']) : defaultDirectorySources,
    );
  }

  static bool isVersion(String value) => _version.hasMatch(value);

  static int compareVersions(String left, String right) {
    final a = left.split('.');
    final b = right.split('.');
    for (var i = 0; i < 3; i++) {
      final cmp = int.parse(a[i]).compareTo(int.parse(b[i]));
      if (cmp != 0) return cmp;
    }
    return 0;
  }

  Uri searchUri(String keyword, int page) =>
      Uri.https(webHost, search['path']!, {
        'aid': '8662',
        search['keyword']!: keyword,
        if (page > 1) search['page']!: '$page',
      });

  Uri recommendationsUri(String seriesId) => Uri.https(
    webHost,
    recommendations['path']!,
    {recommendations['series']!: seriesId},
  );

  static Map<String, dynamic> _section(Object? value, Set<String> fields) {
    if (value is! Map<String, dynamic> ||
        value.length != fields.length ||
        !value.keys.every(fields.contains)) {
      throw const FormatException('Unknown or missing API package fields');
    }
    return value;
  }

  static Map<String, String> _rules(Object? value, Set<String> fields) {
    final data = _section(value, fields);
    return Map.unmodifiable(
      data.map((key, rule) {
        if (rule is! String ||
            rule.length > 128 ||
            !(key == 'path' ? _path : _field).hasMatch(rule)) {
          throw const FormatException('Invalid API package rule');
        }
        return MapEntry(key, rule);
      }),
    );
  }
}

void _validateConstants(Uint8List bytes) {
  final decoded = jsonDecode(utf8.decode(bytes));
  if (decoded is! Map ||
      decoded.length != 4 ||
      !_exactHex(decoded['magic'], 32) ||
      !_exactHex(decoded['key'], 64) ||
      !_exactHex(decoded['sbox'], 2048)) {
    throw const FormatException('Invalid resolver constants');
  }
  final table = decoded['hashTable'];
  if (table is! List || table.length != 64) {
    throw const FormatException('Invalid resolver constants');
  }
  for (final value in table) {
    if (value is! int || value < 0 || value > 0xFFFFFFFF) {
      throw const FormatException('Invalid resolver constants');
    }
  }
}

bool _exactHex(Object? value, int length) =>
    value is String && value.length == length && _hex.hasMatch(value);
