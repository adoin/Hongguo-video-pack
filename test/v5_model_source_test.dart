import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hongguo_studio/data/visitor_identity.dart';
import 'package:hongguo_studio/data/v5/installation.dart';
import 'package:hongguo_studio/data/v5/model_source.dart';
import 'package:hongguo_studio/data/v5/signing.dart';

class StoredInstallation implements V5InstallationStorage {
  String value = jsonEncode(
    V5Installation(
      visitor: RegisteredVisitor('1000000000000000001', '1000000000000000002'),
      createdAt: 1700000000000,
      cdid: '00000000-0000-4000-8000-000000000001',
      clientudid: '00000000-0000-4000-8000-000000000002',
      openudid: '0000000000000001',
      egdi: 'synthetic_installation_egdi',
      cookies: const {'odin_tt': 'synthetic_cookie'},
    ).toJson(),
  );
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String value) async {
    this.value = value;
  }
}

class RecordingSecurity implements V5RequestSecurity {
  RecordingSecurity(this.onPrepare);
  final void Function() onPrepare;
  V5RequestInput? input;
  @override
  Future<void> prepare(V5Installation installation) async => onPrepare();
  @override
  Future<Map<String, String>> sign(
    V5RequestInput input,
    V5Installation installation,
  ) async {
    this.input = input;
    return {
      for (final h in [
        'x-argus',
        'x-gorgon',
        'x-helios',
        'x-ladon',
        'x-medusa',
      ])
        h: 'synthetic_signature',
      'x-khronos': '${input.khronos}',
    };
  }
}

void main() {
  test(
    'wire gzip, body digest and request timestamp bind after SDK preparation',
    () async {
      var clock = DateTime.fromMillisecondsSinceEpoch(1700000000000);
      final security = RecordingSecurity(
        () => clock = clock.add(const Duration(seconds: 40)),
      );
      var requests = 0;
      final client = MockClient((r) async {
        requests++;
        expect(r.url.toString(), security.input!.url);
        expect(
          r.url.queryParameters['klink_egdi'],
          'synthetic_installation_egdi',
        );
        expect(r.bodyBytes, security.input!.body);
        expect(
          r.headers['x-ss-stub'],
          md5.convert(r.bodyBytes).toString().toUpperCase(),
        );
        expect(r.headers['x-khronos'], '1700000040');
        expect(r.headers['cookie'], 'odin_tt=synthetic_cookie');
        expect(r.followRedirects, false);
        final body = jsonDecode(utf8.decode(gzip.decode(r.bodyBytes))) as Map;
        expect((body['mixed_video_id_map'] as Map)['1004'], [
          '1000000000000000003',
        ]);
        return http.Response('{"code":0,"data":{}}', 200);
      });
      final installations = V5InstallationStore(
        storage: StoredInstallation(),
        client: client,
        registrationHeader: const {},
        userAgent: 'synthetic',
      );
      final source = V5ModelSource(
        client: client,
        installations: installations,
        security: security,
        profile: const {'aid': '8662', 'version_name': '7.4.3.32'},
        userAgent: 'synthetic',
        now: () => clock,
      );
      await source.fetchModel('1000000000000000003');
      expect(requests, 1);
    },
  );
  test(
    'empty response is explicit and next request returns to the network',
    () async {
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        return http.Response('', 200);
      });
      final source = V5ModelSource(
        client: client,
        installations: V5InstallationStore(
          storage: StoredInstallation(),
          client: client,
          registrationHeader: const {},
          userAgent: 'synthetic',
        ),
        security: RecordingSecurity(() {}),
        profile: const {'aid': '8662'},
        userAgent: 'synthetic',
      );
      for (var i = 0; i < 2; i++) {
        await expectLater(
          source.fetchModel('1000000000000000003'),
          throwsA(
            isA<V5SourceFailure>().having(
              (e) => e.reason,
              'reason',
              'empty_response',
            ),
          ),
        );
      }
      expect(requests, 2);
    },
  );
}
