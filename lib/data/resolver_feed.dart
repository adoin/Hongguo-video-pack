import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'api_package.dart';

/// Direct HTTPS document for v5 constants. Release attachments redirect, and
/// the client does not follow redirects.
const resolverDataFeed =
    'https://raw.githubusercontent.com/adoin/Hongguo-video-pack/resolver-data/feed.json';

List<String> feedUrls() {
  const edge = String.fromEnvironment('HONGPUTAO_API_FEED');
  const vps = String.fromEnvironment('HONGPUTAO_API_FALLBACK_FEED');
  final configured = [edge, vps].where((value) => value.isNotEmpty).toList();
  if (configured.isNotEmpty) return configured;
  return const ['https://adoin.github.io/Hongputao-api/feed.json'];
}

/// Highest valid resolver document among the feeds. A bad copy is skipped.
Future<ResolverMaterial?> scanResolverFeeds(
  http.Client client,
  List<String> urls, {
  Duration timeout = const Duration(seconds: 6),
}) async {
  ResolverMaterial? best;
  for (final url in urls.take(3)) {
    try {
      final json = await readApiFeed(client, url, timeout);
      final digest = json['digest'];
      final body = json['body'];
      if (digest is! String || body is! String) continue;
      final bytes = base64Decode(body);
      if (digest != 'sha256:${sha256.convert(bytes)}') continue;
      final resolver = ApiPackage.decode(bytes).resolver;
      if (resolver == null) continue;
      if (best == null ||
          ApiPackage.compareVersions(resolver.version, best.version) > 0) {
        best = resolver;
      }
    } on Object {
      // This feed cannot replace a resolver that already verified.
    }
  }
  return best;
}

Future<Map<String, dynamic>> readApiFeed(
  http.Client client,
  String url,
  Duration timeout,
) async {
  final abort = Completer<void>();
  try {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        !uri.path.endsWith('/feed.json')) {
      throw const FormatException('Invalid API feed URL');
    }
    final request = http.AbortableRequest('GET', uri, abortTrigger: abort.future)
      ..followRedirects = false
      ..headers['accept'] = 'application/json';
    final response = await client.send(request).timeout(timeout);
    if (response.statusCode != 200) {
      await response.stream.listen(null).cancel();
      throw StateError('API package feed HTTP ${response.statusCode}');
    }
    final data = await _readBytes(
      response.stream,
      ApiPackage.maxBytes * 2,
    ).timeout(timeout);
    final json = jsonDecode(utf8.decode(data));
    if (json is! Map<String, dynamic>) {
      throw const FormatException('Invalid API feed');
    }
    return json;
  } finally {
    if (!abort.isCompleted) abort.complete();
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
