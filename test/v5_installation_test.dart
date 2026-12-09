import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hongguo_studio/data/v5/installation.dart';

class MemoryInstallationStorage implements V5InstallationStorage {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String value) async {
    this.value = value;
  }
}

void main() {
  test(
    'concurrent registration persists own identity and reopens offline',
    () async {
      final storage = MemoryInstallationStorage();
      var requests = 0;
      final client = MockClient((r) async {
        requests++;
        expect(r.url.host, 'log5-applog.fqnovel.com');
        expect(r.followRedirects, false);
        expect(r.headers.containsKey('cookie'), false);
        expect(r.bodyBytes.take(2), [0x74, 0x63]);
        return http.Response(
          jsonEncode({
            'device_id_str': '1000000000000000001',
            'install_id_str': '1000000000000000002',
            'klink_egdi': 'synthetic_installation_egdi',
          }),
          200,
          headers: {
            'set-cookie':
                'install_id=1000000000000000002; Path=/, odin_tt=synthetic_own_cookie; Path=/',
          },
        );
      });
      final store = V5InstallationStore(
        storage: storage,
        client: client,
        registrationHeader: const {'aid': 8662},
        userAgent: 'synthetic-test',
      );
      final values = await Future.wait([store.get(), store.get()]);
      expect(requests, 1);
      expect(identical(values[0], values[1]), true);
      final result = values[0];
      expect(result.cookies['odin_tt'], 'synthetic_own_cookie');
      expect(result.parameters['klink_egdi'], 'synthetic_installation_egdi');
      expect(result.toString(), isNot(contains('1000000000000000001')));
      final reopened = await V5InstallationStore(
        storage: storage,
        client: MockClient((_) async => throw StateError('Offline expected')),
        registrationHeader: const {},
        userAgent: 'synthetic-test',
      ).get();
      expect(reopened.parameters, result.parameters);
      expect(reopened.cookieHeader, result.cookieHeader);
      expect(reopened.createdAt, result.createdAt);
      await Future.wait([
        store.acceptSourceCookies(
          'odin_tt=deleted; Max-Age=0, passport_csrf_token=next; Path=/',
        ),
        store.acceptSourceCookies(
          'store-region=cn; Expires=Wed, 21 Oct 2037 07:28:00 GMT, unrelated=value',
        ),
      ]);
      final updated = await store.get();
      expect(updated.cookies.containsKey('odin_tt'), false);
      expect(updated.cookies['passport_csrf_token'], 'next');
      expect(updated.cookies['store-region'], 'cn');
      expect(updated.cookies.containsKey('unrelated'), false);
      expect(updated.visitor.deviceId, result.visitor.deviceId);
      expect(updated.egdi, result.egdi);
    },
  );
  test(
    'corrupt persistent identity does not trigger silent replacement',
    () async {
      final storage = MemoryInstallationStorage()..value = '{broken';
      var requests = 0;
      final store = V5InstallationStore(
        storage: storage,
        client: MockClient((_) async {
          requests++;
          return http.Response('', 500);
        }),
        registrationHeader: const {},
        userAgent: 'test',
      );
      await expectLater(store.get(), throwsFormatException);
      expect(requests, 0);
      expect(storage.value, '{broken');
    },
  );
  test(
    'failed registration stores no identity and permits a later retry',
    () async {
      final storage = MemoryInstallationStorage();
      var requests = 0;
      final store = V5InstallationStore(
        storage: storage,
        client: MockClient((_) async {
          requests++;
          return http.Response('', 503);
        }),
        registrationHeader: const {},
        userAgent: 'test',
      );
      await expectLater(store.get(), throwsException);
      await expectLater(store.get(), throwsException);
      expect(requests, 2);
      expect(storage.value, isNull);
    },
  );
}
