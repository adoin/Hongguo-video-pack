import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hongguo_studio/data/v5/sdi_payload.dart';
import 'package:hongguo_studio/data/v5/sdi_request.dart';
import 'package:hongguo_studio/data/v5/sdk_exchange.dart';
import 'package:hongguo_studio/data/v5/wire.dart';

const profile = <String, String>{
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
const deviceId = '9000000000000001';
const installId = '9000000000000002';
const cdid = '00000000-0000-4000-8000-000000000003';

void main() {
  final codec = SdiType2Codec(commonKey: List.generate(32, (i) => i + 1));
  final now = DateTime.utc(2026, 1, 1);
  test(
    'minimal request matches official constructor/packer with synthetic overrides',
    () {
      final body = SdiRequestPayload(
        profile: profile,
        deviceId: deviceId,
      ).encode();
      expect(body.length, 1149);
      expect(
        sha256.convert(body).toString(),
        '4c968585bdfd82f28bfc8c81189ded83af99ff436908e6b650d217c3b7bfa6e8',
      );
      final wire = WireMessage.decode(body);
      expect(wire.optional(2, 2), isNull);
      expect(utf8.decode(wire.required(8, 2).bytes), deviceId);
      final env = WireMessage.decode(wire.required(1, 2).bytes);
      expect(utf8.decode(env.required(1, 2).bytes), '!notset!');
      expect(utf8.decode(env.required(2, 2).bytes), 'TestBrand');
      expect(utf8.decode(env.required(89, 2).bytes), '!notset!');
      expect(
        env.required(107, 0).integer,
        (BigInt.one << 64) - BigInt.from(999999),
      );
    },
  );

  test(
    'exchange binds actual bytes, own IDs and SDK query; accepts inner 202',
    () async {
      SdiSigningInput? signed;
      final client = MockClient((request) async {
        expect(request.url.host, SdkExchange.host);
        expect(request.url.path, SdkExchange.path);
        expect(request.url.queryParameters['did'], deviceId);
        expect(request.url.queryParameters['iid'], installId);
        expect(request.url.queryParameters['cdid'], cdid);
        expect(
          request.url.queryParameters['klink_egdi'],
          'synthetic_installation_egdi',
        );
        expect(request.url.queryParameters['client_type'], 'inhouse');
        expect(request.url.queryParameters['region_type'], 'ml');
        expect(request.url.queryParameters['mode'], '2');
        expect(request.headers['user-agent'], 'ByteDance-MSSDK');
        expect(
          request.headers['x-ss-stub'],
          md5.convert(request.bodyBytes).toString().toUpperCase(),
        );
        expect(signed!.body, request.bodyBytes);
        final outer = WireMessage.decode(request.bodyBytes);
        final inner = WireMessage.decode(
          codec.decode(outer.required(4, 2).bytes, payloadKind: 2),
        );
        expect(
          utf8.decode(inner.required(2, 2).bytes),
          'prior-synthetic-ticket',
        );
        expect(utf8.decode(inner.required(8, 2).bytes), deviceId);
        final response =
            (WireWriter()
                  ..string(1, 'new-synthetic-ticket')
                  ..signed(2, BigInt.from(202)))
                .finish();
        final envelope =
            (WireWriter()
                  ..signed(1, BigInt.from(0x20120312))
                  ..signed(2, BigInt.one)
                  ..number(5, 2)
                  ..bytes(6, codec.encode(response, nonce: [9, 8, 7, 6])))
                .finish();
        return http.Response.bytes(envelope, 200);
      });
      final exchange = SdkExchange(
        client: client,
        codec: codec,
        licenseId: 123,
        profile: profile,
        clock: () => now,
        headersForRequest: (input) async {
          signed = input;
          return {'x-khronos': '${input.khronos}', 'lc': '101'};
        },
      );
      final reply = await exchange.exchange(
        deviceId: deviceId,
        installId: installId,
        cdid: cdid,
        egdi: 'synthetic_installation_egdi',
        cookies: {'store-region': 'cn'},
        previousTicket: 'prior-synthetic-ticket',
      );
      expect(reply.statusCode, 202);
      expect(reply.ticket, 'new-synthetic-ticket');
      expect(signed.toString(), isNot(contains(deviceId)));
    },
  );

  test(
    'signer cannot replace transport headers or sign a different timestamp',
    () async {
      var requests = 0;
      for (final headers in [
        {'cookie': 'secret'},
        {'x-khronos': '1'},
      ]) {
        final exchange = SdkExchange(
          client: MockClient((_) async {
            requests++;
            return http.Response('', 200);
          }),
          codec: codec,
          licenseId: 123,
          profile: profile,
          clock: () => now,
          headersForRequest: (_) async => headers,
        );
        await expectLater(
          exchange.exchange(
            deviceId: deviceId,
            installId: installId,
            cdid: cdid,
            cookies: {},
          ),
          throwsA(
            isA<SdkExchangeFailure>().having(
              (e) => e.stage,
              'stage',
              'signing_headers',
            ),
          ),
        );
      }
      expect(requests, 0);
    },
  );

  test(
    'HTTP rate limit is surfaced without identity replacement or retry',
    () async {
      var requests = 0;
      final exchange = SdkExchange(
        client: MockClient((_) async {
          requests++;
          return http.Response('private-body', 429);
        }),
        codec: codec,
        licenseId: 123,
        profile: profile,
        headersForRequest: (_) async => {},
      );
      await expectLater(
        exchange.exchange(
          deviceId: deviceId,
          installId: installId,
          cdid: cdid,
          cookies: {},
        ),
        throwsA(
          isA<SdkExchangeFailure>().having((e) => e.httpStatus, 'HTTP', 429),
        ),
      );
      expect(requests, 1);
    },
  );

  test('response budget is applied before decode', () async {
    final exchange = SdkExchange(
      client: MockClient(
        (_) async => http.Response.bytes(List.filled(65537, 0), 200),
      ),
      codec: codec,
      licenseId: 123,
      profile: profile,
      headersForRequest: (_) async => {},
    );
    await expectLater(
      exchange.exchange(
        deviceId: deviceId,
        installId: installId,
        cdid: cdid,
        cookies: {},
      ),
      throwsA(
        isA<SdkExchangeFailure>().having(
          (e) => e.stage,
          'stage',
          'response_limit',
        ),
      ),
    );
  });
}
