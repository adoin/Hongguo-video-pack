// SPDX-License-Identifier: GPL-3.0-only
// Range semantics: https://www.rfc-editor.org/rfc/rfc9110.html#section-14
// Source URLs and redirect hosts must come from separately verified official
// metadata. No unsigned/latest-version discovery or third-party fallback here.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'apk_materials.dart';

/// Contains no URL, query, response body, or authentication material in errors.
class ApkMaterialDownloadException implements Exception {
  const ApkMaterialDownloadException(this.reason, {this.statusCode});
  final String reason;
  final int? statusCode;
  @override
  String toString() =>
      'APK material download failed: $reason'
      '${statusCode == null ? '' : ' (HTTP $statusCode)'}';
}

/// An explicitly selected, version-pinned official container location.
/// Host names are exact matches; wildcard/suffix redirect trust is unsupported.
class OfficialApkDownload {
  OfficialApkDownload({
    required this.uri,
    required Set<String> allowedHosts,
    this.profile = OfficialApkProfile.hongguo74332,
  }) : allowedHosts = Set.unmodifiable(
         allowedHosts.map((host) => host.toLowerCase()),
       ) {
    _validateUri(uri, this.allowedHosts);
  }

  final Uri uri;
  final Set<String> allowedHosts;
  final OfficialApkProfile profile;

  @override
  String toString() =>
      'OfficialApkDownload(${profile.versionName}, [URL redacted])';
}

/// Uses small, exact HTTPS byte ranges. A server ignoring Range is rejected at
/// headers, without consuming its full response. TLS verification stays enabled.
/// The caller owns an injected client; this object owns its default IOClient.
class HttpsApkRangeSource implements ApkRangeSource {
  HttpsApkRangeSource({
    required Uri uri,
    required this.length,
    required Set<String> allowedHosts,
    http.Client? client,
    this.chunkBytes = 1024 * 1024,
    this.maxDownloadBytes = 16 * 1024 * 1024,
    this.maxRequests = 64,
    this.maxRedirects = 2,
    this.requestTimeout = const Duration(seconds: 25),
    this.totalTimeout = const Duration(minutes: 3),
  }) : _initialUri = uri,
       _allowedHosts = Set.unmodifiable(
         allowedHosts.map((host) => host.toLowerCase()),
       ),
       _ownsClient = client == null,
       _client = client ?? IOClient(HttpClient()..autoUncompress = false) {
    _validateUri(uri, _allowedHosts);
    if (length <= 0 ||
        length > 512 * 1024 * 1024 ||
        chunkBytes <= 0 ||
        chunkBytes > 4 * 1024 * 1024 ||
        maxDownloadBytes <= 0 ||
        maxDownloadBytes > 64 * 1024 * 1024 ||
        maxRequests <= 0 ||
        maxRequests > 256 ||
        maxRedirects < 0 ||
        maxRedirects > 5 ||
        requestTimeout <= Duration.zero ||
        totalTimeout <= Duration.zero) {
      throw ArgumentError('Invalid APK range limits');
    }
  }

  final Uri _initialUri;
  final Set<String> _allowedHosts;
  final http.Client _client;
  final bool _ownsClient;
  @override
  final int length;
  final int chunkBytes, maxDownloadBytes, maxRequests, maxRedirects;
  final Duration requestTimeout, totalTimeout;
  final _elapsed = Stopwatch();
  final _activeAborts = <Completer<void>>{};
  Future<void> _pending = Future.value();
  Uri? _resolvedUri;
  String? _strongEtag;
  bool _closed = false, _failed = false;
  int _reservedBytes = 0, _requestCount = 0, _receivedBytes = 0;

  int get receivedBytes => _receivedBytes;
  int get requestCount => _requestCount;

  @override
  Future<Uint8List> readRange(int offset, int count) {
    // Serialize requests so budgets, validators and redirect pinning describe
    // one object consistently even when a caller requests concurrent ranges.
    final operation = _pending.then((_) => _readRange(offset, count));
    _pending = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<Uint8List> _readRange(int offset, int count) async {
    if (_closed || _failed) {
      throw const ApkMaterialDownloadException('source_unavailable');
    }
    if (offset < 0 ||
        count < 0 ||
        count > 32 * 1024 * 1024 ||
        offset + count > length) {
      throw ArgumentError('Invalid APK byte range');
    }
    if (count == 0) return Uint8List(0);
    if (!_elapsed.isRunning) _elapsed.start();
    if (_reservedBytes + count > maxDownloadBytes) {
      throw const ApkMaterialDownloadException('byte_budget');
    }
    final result = BytesBuilder(copy: false);
    try {
      while (result.length < count) {
        final remaining = count - result.length;
        final size = remaining < chunkBytes ? remaining : chunkBytes;
        result.add(await _getChunk(offset + result.length, size));
      }
      return result.takeBytes();
    } catch (_) {
      _failed = true;
      rethrow;
    }
  }

  Duration _remaining(Duration perRequest, Stopwatch requestClock) {
    final total = totalTimeout - _elapsed.elapsed;
    final request = perRequest - requestClock.elapsed;
    final duration = total < request ? total : request;
    if (duration <= Duration.zero) {
      throw const ApkMaterialDownloadException('timeout');
    }
    return duration;
  }

  Future<Uint8List> _getChunk(int offset, int count) async {
    var target = _resolvedUri ?? _initialUri;
    final visited = <Uri>{};
    for (var redirects = 0; redirects <= maxRedirects; redirects++) {
      if (_closed) throw const ApkMaterialDownloadException('closed');
      _validateUri(target, _allowedHosts);
      if (!visited.add(target)) {
        throw const ApkMaterialDownloadException('redirect_loop');
      }
      if (_requestCount >= maxRequests ||
          _reservedBytes + count > maxDownloadBytes) {
        throw const ApkMaterialDownloadException('request_budget');
      }
      _requestCount++;
      _reservedBytes += count;
      final requestClock = Stopwatch()..start();
      final abort = Completer<void>();
      _activeAborts.add(abort);
      void cancel() {
        if (!abort.isCompleted) abort.complete();
      }

      http.StreamedResponse? response;
      var bodyHandled = false;
      try {
        final request =
            http.AbortableRequest('GET', target, abortTrigger: abort.future)
              ..followRedirects = false
              ..maxRedirects = 0;
        request.headers.addAll({
          'range': 'bytes=$offset-${offset + count - 1}',
          'accept-encoding': 'identity',
          'accept': 'application/octet-stream',
        });
        final validator = _strongEtag;
        if (validator != null) request.headers['if-match'] = validator;
        final headersTimeout = _remaining(requestTimeout, requestClock);
        response = await _client
            .send(request)
            .timeout(
              headersTimeout,
              onTimeout: () {
                cancel();
                throw const ApkMaterialDownloadException('timeout');
              },
            );
        if ({301, 302, 303, 307, 308}.contains(response.statusCode)) {
          final location = response.headers['location'];
          if (location == null ||
              location.length > 8192 ||
              redirects == maxRedirects) {
            throw const ApkMaterialDownloadException('redirect_limit');
          }
          final next = target.resolve(location);
          _validateUri(next, _allowedHosts);
          // Cancel rather than drain a redirect body with an untrusted length.
          await _cancelBody(response);
          bodyHandled = true;
          cancel();
          target = next;
          continue;
        }
        if (response.statusCode != 206) {
          throw ApkMaterialDownloadException(
            response.statusCode == 200 ? 'range_ignored' : 'range_status',
            statusCode: response.statusCode,
          );
        }
        final match = RegExp(
          r'^bytes (\d+)-(\d+)/(\d+)$',
          caseSensitive: false,
        ).firstMatch(response.headers['content-range']?.trim() ?? '');
        if (match == null ||
            int.tryParse(match[1]!) != offset ||
            int.tryParse(match[2]!) != offset + count - 1 ||
            int.tryParse(match[3]!) != length) {
          throw const ApkMaterialDownloadException('content_range');
        }
        final contentLength = response.headers['content-length'];
        if (contentLength != null && int.tryParse(contentLength) != count) {
          throw const ApkMaterialDownloadException('content_length');
        }
        final encoding = response.headers['content-encoding']
            ?.trim()
            .toLowerCase();
        if (encoding != null && encoding != 'identity') {
          throw const ApkMaterialDownloadException('content_encoding');
        }
        final etag = response.headers['etag'];
        if (_strongEtag != null && etag != _strongEtag) {
          throw const ApkMaterialDownloadException('object_changed');
        }
        if (_strongEtag == null &&
            etag != null &&
            etag.length <= 256 &&
            etag.startsWith('"') &&
            etag.endsWith('"')) {
          _strongEtag = etag;
        }
        final bodyTimeout = _remaining(requestTimeout, requestClock);
        bodyHandled = true;
        final bytes = await _readBody(response, count, bodyTimeout, cancel);
        _resolvedUri = target;
        _receivedBytes += bytes.length;
        return bytes;
      } on ApkMaterialDownloadException {
        rethrow;
      } catch (_) {
        // Network exceptions can include a complete signed URL. Never expose
        // those strings in application logs or error messages.
        throw const ApkMaterialDownloadException('transport');
      } finally {
        if (response != null && !bodyHandled) await _cancelBody(response);
        cancel();
        _activeAborts.remove(abort);
      }
    }
    throw const ApkMaterialDownloadException('redirect_limit');
  }

  Future<Uint8List> _readBody(
    http.StreamedResponse response,
    int count,
    Duration timeout,
    void Function() abort,
  ) async {
    final done = Completer<Uint8List>();
    final bytes = BytesBuilder(copy: false);
    void fail(String reason) {
      if (!done.isCompleted) {
        done.completeError(ApkMaterialDownloadException(reason));
      }
      abort();
    }

    final subscription = response.stream.listen(
      (chunk) {
        if (done.isCompleted) return;
        if (bytes.length + chunk.length > count) {
          fail('body_oversize');
        } else {
          bytes.add(chunk);
        }
      },
      onError: (Object _, StackTrace _) => fail('body_transport'),
      onDone: () {
        if (done.isCompleted) return;
        if (bytes.length != count) {
          fail('body_truncated');
        } else {
          done.complete(bytes.takeBytes());
        }
      },
    );
    final timer = Timer(timeout, () => fail('timeout'));
    try {
      return await done.future;
    } finally {
      timer.cancel();
      await subscription.cancel();
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final abort in _activeAborts) {
      if (!abort.isCompleted) abort.complete();
    }
    if (_ownsClient) _client.close();
  }
}

Future<void> _cancelBody(http.StreamedResponse response) async {
  final subscription = response.stream.listen(
    (_) {},
    onError: (Object _, StackTrace _) {},
  );
  try {
    await subscription.cancel();
  } catch (_) {
    // Disposal must not replace the original redacted protocol exception.
  }
}

void _validateUri(Uri uri, Set<String> allowedHosts) {
  if (allowedHosts.isEmpty ||
      allowedHosts.any(
        (host) => !RegExp(r'^[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$').hasMatch(host),
      )) {
    throw const ApkMaterialDownloadException('invalid_host_allowlist');
  }
  if (uri.scheme != 'https' ||
      !uri.hasAuthority ||
      uri.userInfo.isNotEmpty ||
      uri.fragment.isNotEmpty ||
      uri.port != 443 ||
      !allowedHosts.contains(uri.host.toLowerCase())) {
    throw const ApkMaterialDownloadException('untrusted_uri');
  }
}

/// Cache-first production entry point. A verified local APK can be explicitly
/// imported. Remote import requires separately confirmed URL + exact host list.
/// There is deliberately no built-in URL: the observed old official link now
/// redirects to an unverified third-party host and contains a different APK.
Future<VerifiedApkMaterials> loadVerifiedApkMaterials({
  required Directory cacheDirectory,
  OfficialApkProfile profile = OfficialApkProfile.hongguo74332,
  File? localApk,
  OfficialApkDownload? download,
  http.Client? client,
}) async {
  final store = ApkMaterialStore(
    cacheDirectory: cacheDirectory,
    profile: profile,
  );
  final cached = await store.open();
  if (cached != null) return cached;
  if (localApk != null) return store.importApk(localApk);
  if (download == null) {
    throw const ApkMaterialDownloadException('verified_source_required');
  }
  if (download.profile.sha256 != profile.sha256 ||
      download.profile.size != profile.size ||
      download.profile.versionName != profile.versionName ||
      ApkMaterial.values.any((kind) {
        final requested = profile.entries[kind],
            selected = download.profile.entries[kind];
        return requested == null ||
            selected == null ||
            requested.name != selected.name ||
            requested.size != selected.size ||
            requested.sha256 != selected.sha256;
      })) {
    throw const ApkMaterialDownloadException('profile_mismatch');
  }
  final source = HttpsApkRangeSource(
    uri: download.uri,
    length: profile.size,
    allowedHosts: download.allowedHosts,
    client: client,
  );
  try {
    return await store.importRanges(source);
  } finally {
    source.close();
  }
}
