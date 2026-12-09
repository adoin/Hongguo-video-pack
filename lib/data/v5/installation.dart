// SPDX-License-Identifier: GPL-3.0-only
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../visitor_identity.dart';

Map<String, String?> _sourceCookieUpdates(String header) {
  const allowed = {
    'install_id',
    'ttreq',
    'store-region',
    'store-region-src',
    'odin_tt',
    'passport_csrf_token',
    'passport_csrf_token_default',
  };
  final result = <String, String?>{};
  for (final part in header.split(RegExp(r',(?=\s*[A-Za-z0-9_-]+=)'))) {
    try {
      final cookie = Cookie.fromSetCookieValue(part.trim());
      if (!allowed.contains(cookie.name)) continue;
      final expired = cookie.maxAge != null
          ? cookie.maxAge! <= 0
          : cookie.expires != null &&
                !cookie.expires!.isAfter(DateTime.now().toUtc());
      result[cookie.name] = expired || cookie.value.isEmpty
          ? null
          : cookie.value;
    } on FormatException {
      // A malformed unrelated cookie cannot erase a verified source session.
    }
  }
  return result;
}

/// One installation's own registration and stable installation identifiers.
final class V5Installation {
  V5Installation({
    required this.visitor,
    required this.createdAt,
    required this.cdid,
    required this.openudid,
    required this.clientudid,
    required Map<String, String> cookies,
    this.egdi,
  }) : cookies = Map.unmodifiable(cookies) {
    if (createdAt <= 0 ||
        !RegExp(r'^[a-f0-9-]{36}$').hasMatch(cdid) ||
        !RegExp(r'^[a-f0-9-]{36}$').hasMatch(clientudid) ||
        !RegExp(r'^[a-f0-9]{16}$').hasMatch(openudid) ||
        (egdi != null && !_isEgdi(egdi!)) ||
        cookies.length > 16 ||
        cookies.entries.any(
          (e) =>
              !RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(e.key) ||
              e.value.length > 4096 ||
              RegExp(r'[;\r\n]').hasMatch(e.value),
        )) {
      throw const FormatException('Invalid installation state');
    }
  }
  final RegisteredVisitor visitor;
  final int createdAt;
  final String cdid, openudid, clientudid;
  final String? egdi;
  final Map<String, String> cookies;
  Map<String, String> get parameters => {
    ...visitor.parameters,
    'cdid': cdid,
    'klink_egdi': ?egdi,
  };
  static bool _isEgdi(String value) =>
      RegExp(r'^[A-Za-z0-9+/_=-]{1,256}$').hasMatch(value);
  String get cookieHeader =>
      cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
  Map<String, Object> toJson() => {
    'version': 1,
    ...visitor.parameters,
    'createdAt': createdAt,
    'cdid': cdid,
    'openudid': openudid,
    'clientudid': clientudid,
    'klink_egdi': ?egdi,
    'cookies': cookies,
  };
  factory V5Installation.fromJson(Map<String, dynamic> j) {
    if (j['version'] != 1) throw const FormatException('Installation version');
    return V5Installation(
      visitor: RegisteredVisitor(j['device_id'] as String, j['iid'] as String),
      createdAt: j['createdAt'] as int,
      cdid: j['cdid'] as String,
      openudid: j['openudid'] as String,
      clientudid: j['clientudid'] as String,
      cookies: Map<String, String>.from(j['cookies'] as Map),
      egdi: j['klink_egdi'] as String?,
    );
  }
  @override
  String toString() => 'V5Installation([redacted])';
}

abstract interface class V5InstallationStorage {
  Future<String?> read();
  Future<void> write(String value);
}

final class SecureV5InstallationStorage implements V5InstallationStorage {
  SecureV5InstallationStorage({FlutterSecureStorage? storage})
    : storage =
          storage ??
          const FlutterSecureStorage(
            wOptions: WindowsOptions(useBackwardCompatibility: false),
          );
  final FlutterSecureStorage storage;
  static const key = 'hongputao.official-v5.installation.1';
  @override
  Future<String?> read() => storage.read(key: key);
  @override
  Future<void> write(String value) => storage.write(key: key, value: value);
}

/// A caller supplies one coherent source profile for registration and signing.
/// Registration never imports a device identity or token from an official app.
final class V5InstallationStore {
  V5InstallationStore({
    required this.storage,
    required this.client,
    required Map<String, Object> registrationHeader,
    required this.userAgent,
    DateTime Function()? now,
  }) : registrationHeader = Map.unmodifiable(registrationHeader),
       now = now ?? DateTime.now;
  final V5InstallationStorage storage;
  final http.Client client;
  final Map<String, Object> registrationHeader;
  final String userAgent;
  final DateTime Function() now;
  Future<V5Installation>? _pending;
  V5Installation? _current;
  Future<void> _cookieTail = Future.value();
  Future<V5Installation> get() {
    if (_current != null) return Future.value(_current);
    return _pending ??= _load().whenComplete(() => _pending = null);
  }

  /// Only cookies returned by this installation's allowlisted source are passed
  /// here. Serialize updates so parallel requests cannot overwrite each other.
  Future<void> acceptSourceCookies(String? header) {
    if (header == null || header.isEmpty) return Future.value();
    if (header.length > 32768) {
      throw const FormatException('Cookie header size');
    }
    final update = _cookieTail.then((_) async {
      final previous = await get();
      final cookies = {...previous.cookies};
      for (final entry in _sourceCookieUpdates(header).entries) {
        if (entry.value == null) {
          cookies.remove(entry.key);
        } else {
          cookies[entry.key] = entry.value!;
        }
      }
      final next = V5Installation(
        visitor: previous.visitor,
        createdAt: previous.createdAt,
        cdid: previous.cdid,
        openudid: previous.openudid,
        clientudid: previous.clientudid,
        cookies: cookies,
        egdi: previous.egdi,
      );
      await storage.write(jsonEncode(next.toJson()));
      _current = next;
    });
    _cookieTail = update.then<void>((_) {}, onError: (Object _) {});
    return update;
  }

  Future<V5Installation> _load() async {
    final stored = await storage.read();
    if (stored != null) {
      // Corruption is surfaced without discarding the previous identity or
      // silently registering another visitor after an ambiguous failure.
      if (stored.length > 32768) {
        throw const FormatException('Installation size');
      }
      return _current = V5Installation.fromJson(
        jsonDecode(stored) as Map<String, dynamic>,
      );
    }
    final random = Random.secure();
    String hex(int n) => List.generate(
      n,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    String uuid() {
      final b = List.generate(16, (_) => random.nextInt(256));
      b[6] = (b[6] & 15) | 64;
      b[8] = (b[8] & 63) | 128;
      final h = b.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
      return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
    }

    final created = now().millisecondsSinceEpoch;
    final cdid = uuid(), clientudid = uuid(), openudid = hex(8);
    final header = {
      ...registrationHeader,
      'cdid': cdid,
      'clientudid': clientudid,
      'openudid': openudid,
      'req_id': uuid(),
      'apk_first_install_time': created,
    };
    final bytes = encodeVisitorRegistration(
      utf8.encode(
        jsonEncode({
          'magic_tag': 'ss_app_log',
          '_gen_time': created,
          'header': header,
        }),
      ),
    );
    final request =
        http.Request(
            'POST',
            Uri.https(
              'log5-applog.fqnovel.com',
              '/service/2/device_register/',
              {'tt_data': 'a', 'use_store_region_cookie': '1'},
            ),
          )
          ..followRedirects = false
          ..headers.addAll({
            'content-type': 'application/octet-stream;tt-data=a',
            'log-encode-type': 'gzip',
            'x-ss-stub': md5.convert(bytes).toString().toUpperCase(),
            'x-ss-req-ticket': '$created',
            'sdk-version': '2',
            'user-agent': userAgent,
          })
          ..bodyBytes = bytes;
    final response = await client
        .send(request)
        .timeout(const Duration(seconds: 25));
    if (response.statusCode != 200) {
      await response.stream.listen(null).cancel();
      throw const VisitorInitializationException(
        reason: 'v5_registration_http',
      );
    }
    final body = <int>[];
    final elapsed = Stopwatch()..start();
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 25),
    )) {
      body.addAll(chunk);
      if (body.length > 16384 ||
          elapsed.elapsed > const Duration(seconds: 25)) {
        throw const VisitorInitializationException(
          reason: 'v5_registration_response_limit',
        );
      }
    }
    final j = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
    final registeredEgdi = j['klink_egdi'];
    final cookies = <String, String>{};
    for (final m in RegExp(
      r'(?:^|,\s*)(install_id|ttreq|store-region|store-region-src|odin_tt|passport_csrf_token|passport_csrf_token_default)=([^;,\r\n]+)',
    ).allMatches(response.headers['set-cookie'] ?? '')) {
      cookies[m[1]!] = m[2]!;
    }
    final installation = V5Installation(
      visitor: RegisteredVisitor(
        j['device_id_str'] as String,
        j['install_id_str'] as String,
      ),
      createdAt: created,
      cdid: cdid,
      openudid: openudid,
      clientudid: clientudid,
      cookies: cookies,
      egdi: registeredEgdi is String && V5Installation._isEgdi(registeredEgdi)
          ? registeredEgdi
          : null,
    );
    await storage.write(jsonEncode(installation.toJson()));
    return _current = installation;
  }
}
