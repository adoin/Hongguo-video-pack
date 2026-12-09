import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hongguo_studio/data/v5/sdk_exchange.dart';
import 'package:hongguo_studio/data/v5/sdi_payload.dart';
import 'package:hongguo_studio/data/v5/sdi_session.dart';
import 'package:hongguo_studio/data/v5/sdi_session_coordinator.dart';
import 'package:hongguo_studio/data/v5/wire.dart';

const _profile = <String, String>{
  'aid': '8662',
  'device_platform': 'android',
  'version_name': '7.4.3.32',
  'version_code': '74332',
  'update_version_code': '74332',
  'channel': 'update_64',
  'device_brand': 'TestBrand',
  'device_type': 'TestModel',
  'os_version': '9',
  'resolution': '720*1280',
  'dpi': '320',
  'rom_version': 'test-build release-keys',
  'os_api': '28',
};
const _device = '9000000000000001';
const _install = '9000000000000002';
const _cdid = '00000000-0000-4000-8000-000000000003';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final codec = SdiType2Codec(commonKey: List.generate(32, (i) => i + 1));
  final now = DateTime.utc(2026, 1, 1);
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  http.Response reply(String ticket, int code) {
    final plain =
        (WireWriter()
              ..string(1, ticket)
              ..signed(2, BigInt.from(code)))
            .finish();
    return http.Response.bytes(
      (WireWriter()
            ..signed(1, BigInt.from(0x20120312))
            ..signed(2, BigInt.one)
            ..number(5, 2)
            ..bytes(6, codec.encode(plain, nonce: [1, 2, 3, 4])))
          .finish(),
      200,
    );
  }

  String previous(http.Request request) {
    final wire = WireMessage.decode(request.bodyBytes);
    final body = WireMessage.decode(
      codec.decode(wire.required(4, 2).bytes, payloadKind: 2),
    );
    final field = body.optional(2, 2);
    return field == null ? '' : utf8.decode(field.bytes);
  }

  SdiSessionCoordinator coordinator(
    http.Client client, {
    String version = 'synthetic-sdk-1',
  }) => SdiSessionCoordinator(
    exchange: SdkExchange(
      client: client,
      codec: codec,
      licenseId: 123,
      profile: _profile,
      clock: () => now,
      headersForRequest: (_) async => {'lc': '101'},
    ),
    sdkMaterialVersion: version,
    clock: () => now,
  );
  Future<PreparedSdiSession> prepare(
    SdiSessionCoordinator value, {
    String cdid = _cdid,
  }) => value.prepare(deviceId: _device, installId: _install, cdid: cdid);

  test(
    'stored own ticket is a refresh input after restart, never a TTL shortcut',
    () async {
      final observed = <String>[];
      final client = MockClient((request) async {
        observed.add(previous(request));
        return reply(
          'synthetic-ticket-${observed.length}',
          observed.length == 1 ? 202 : 200,
        );
      });
      final first = coordinator(client);
      final issued = await prepare(first);
      expect(issued.statusCode, 202);
      final sameProcess = await prepare(first);
      expect(sameProcess.statusCode, 200);
      final reopened = await prepare(coordinator(client));
      expect(observed, ['', 'synthetic-ticket-1', 'synthetic-ticket-2']);
      expect(reopened.ticket, 'synthetic-ticket-3');
      expect(reopened.toString(), isNot(contains(reopened.ticket)));
      final stored = await SecureSdiSessionStore().read(
        reopened.installationBinding,
      );
      expect(stored!.expiresAt, isNull);
    },
  );

  test(
    'concurrent prepares coalesce and material/cdid changes isolate tickets',
    () async {
      final gate = Completer<void>();
      final entered = Completer<void>();
      final observed = <String>[];
      final client = MockClient((request) async {
        observed.add(previous(request));
        if (observed.length == 1) {
          entered.complete();
          await gate.future;
        }
        return reply('synthetic-current', 202);
      });
      final value = coordinator(client);
      final a = prepare(value);
      await entered.future;
      final b = prepare(value);
      gate.complete();
      final ready = await Future.wait([a, b]);
      expect(observed.length, 1);
      expect(ready[0].installationBinding, ready[1].installationBinding);
      final moved = await prepare(
        value,
        cdid: '00000000-0000-4000-8000-000000000004',
      );
      expect(moved.installationBinding, isNot(ready[0].installationBinding));
      await prepare(coordinator(client, version: 'synthetic-sdk-2'));
      expect(observed, ['', '', '']);
    },
  );

  test(
    'refresh failure keeps storage but does not return a cached ticket',
    () async {
      var fail = false;
      final client = MockClient(
        (_) async =>
            fail ? http.Response('', 429) : reply('synthetic-current', 200),
      );
      final value = coordinator(client);
      final first = await prepare(value);
      fail = true;
      await expectLater(
        prepare(value),
        throwsA(
          isA<SdiSessionFailure>().having(
            (e) => e.stage,
            'stage',
            'sdk_http_429',
          ),
        ),
      );
      expect(
        await SecureSdiSessionStore().read(first.installationBinding),
        isNotNull,
      );
      fail = false;
      await value.invalidate(
        deviceId: _device,
        installId: _install,
        cdid: _cdid,
      );
      expect(
        await SecureSdiSessionStore().read(first.installationBinding),
        isNull,
      );
    },
  );
}
