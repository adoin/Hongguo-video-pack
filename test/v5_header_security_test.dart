// SPDX-License-Identifier: GPL-3.0-only
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/envelope.dart';
import 'package:hongguo_studio/data/v5/envelope_cipher.dart';
import 'package:hongguo_studio/data/v5/header_security.dart';
import 'package:hongguo_studio/data/v5/installation.dart';
import 'package:hongguo_studio/data/v5/model_source.dart';
import 'package:hongguo_studio/data/v5/sdk_license.dart';
import 'package:hongguo_studio/data/v5/signing.dart';
import 'package:hongguo_studio/data/v5/source_profile.dart';
import 'package:hongguo_studio/data/v5/wire.dart';
import 'package:hongguo_studio/data/visitor_identity.dart';

class _SyntheticLicense implements DecodedSdkLicense {
  @override
  int get licenseId => 123456789;
  @override
  String get appId => '8662';
  @override
  Uint8List requireKeyMaterial(String name, {required int length}) {
    expect(name, 'sign_key');
    expect(length, 32);
    return Uint8List.fromList(List.generate(32, (i) => i));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

V5Installation installation() => V5Installation(
  visitor: RegisteredVisitor('1234567890123456', '2345678901234567'),
  createdAt: 1700000000000,
  cdid: '00000000-0000-4000-8000-000000000001',
  openudid: '0011223344556677',
  clientudid: '00000000-0000-4000-8000-000000000002',
  cookies: {},
);
V5SigningSession snapshot(V5Installation value, {String cached = ''}) =>
    V5SigningSession(
      deviceId: value.visitor.deviceId,
      installId: value.visitor.installId,
      ticket: 'synthetic-current-ticket',
      statusCode: 202,
      mode: V5GorgonMode(0x40, 0x81),
      cachedDeviceTicket: cached,
    );
V5RequestInput input(V5Installation value, {String? deviceId}) =>
    V5RequestInput(
      url: Uri.https('example.com', '/model', {
        ...V5SourceProfile.desktop.query,
        ...value.parameters,
        'device_id': ?deviceId,
      }).toString(),
      khronos: 1700000000,
      body: gzip.encode(utf8.encode('{"synthetic":true}')),
    );
int sint(WireField f) => ((f.integer >> 1) ^ -(f.integer & BigInt.one)).toInt();

void main() {
  final license = _SyntheticLicense();
  final tables = V5CipherTables.fromSubstitutionTables([
    for (var t = 0; t < 4; t++) List.generate(256, (i) => (i + t) & 255),
  ]);
  final magic = List.generate(16, (i) => i);

  test(
    'minimal message binds own identity and keeps current/cache tickets distinct',
    () {
      final own = installation(), request = input(installation());
      final builder = V5MessageBuilder(
        profile: V5SourceProfile.desktop,
        license: license,
        magic: magic,
        processId: 1234,
      );
      final encoded = builder.build(
        input: request,
        installation: own,
        session: snapshot(own, cached: 'synthetic-previous-ticket'),
        field13: List.generate(20, (i) => i),
        messageNonce: 123,
        sequence: 2,
      );
      final message = WireMessage.decode(encoded);
      expect(utf8.decode(message.required(5, 2).bytes), own.visitor.deviceId);
      expect(
        utf8.decode(message.required(16, 2).bytes),
        'synthetic-current-ticket',
      );
      expect(message.required(14, 2).bytes, request.querySm3.sublist(0, 6));
      expect(message.optional(19, 2), isNull);
      expect(message.optional(24, 2), isNull);
      final env = WireMessage.decode(message.required(23, 2).bytes);
      expect(sint(env.required(7, 0)), 1234);
      final device = WireMessage.decode(env.required(12, 2).bytes);
      expect(
        utf8.decode(device.required(5, 2).bytes),
        'synthetic-previous-ticket',
      );
      expect(
        utf8.decode(device.required(30, 2).bytes),
        V5SourceProfile.desktop.model,
      );
      expect(sint(device.required(25, 0)), -999999);
      expect(device.optional(28, 0), isNull);
      expect(device.optional(40, 0), isNull);
      final stats = WireMessage.decode(message.required(15, 2).bytes);
      expect(sint(stats.required(1, 0)), 2);
      expect(sint(stats.required(2, 0)), 694367);
      expect(encoded.length, greaterThanOrEqualTo(239));
    },
  );

  test(
    'adapter prepares once concurrently and binds final wire bytes before six headers',
    () async {
      final own = installation(), request = input(installation());
      var preparations = 0, hashes = 0;
      final security = V5HeaderSecurity(
        profile: V5SourceProfile.desktop,
        license: license,
        tables: tables,
        magic: magic,
        processId: 1234,
        random: Random(7),
        prepareSession: (value) async {
          preparations++;
          return snapshot(value);
        },
        field13: (value) {
          hashes++;
          expect(identical(value, request), isTrue);
          expect(gzip.decode(value.body!), utf8.encode('{"synthetic":true}'));
          return List.generate(20, (i) => i);
        },
        ladon: (_) => base64Encode([0, 0, 0, 10]),
      );
      await expectLater(
        security.sign(request, own),
        throwsA(isA<V5SourceFailure>()),
      );
      await Future.wait([security.prepare(own), security.prepare(own)]);
      expect(preparations, 1);
      final headers = await security.sign(request, own);
      expect(headers.keys.toSet(), {
        'x-argus',
        'x-gorgon',
        'x-helios',
        'x-khronos',
        'x-ladon',
        'x-medusa',
      });
      expect(headers['x-khronos'], '1700000000');
      expect(
        V5MedusaFrame.decode(
          headers['x-medusa']!,
          khronos: request.khronos,
        ).readMode(),
        [0x40, 0x81],
      );
      await expectLater(
        security.sign(input(own, deviceId: '3456789012345678'), own),
        throwsA(isA<V5SourceFailure>()),
      );
      expect(hashes, 1);
    },
  );

  test('local signs are serialized so Ladon state cannot reorder', () async {
    final own = installation();
    var active = 0, maximum = 0, count = 0;
    final security = V5HeaderSecurity(
      profile: V5SourceProfile.desktop,
      license: license,
      tables: tables,
      magic: magic,
      random: Random(9),
      prepareSession: (value) async => snapshot(value),
      field13: (_) async {
        active++;
        maximum = max(maximum, active);
        await Future<void>.delayed(const Duration(milliseconds: 2));
        active--;
        return List.filled(20, 1);
      },
      ladon: (_) => base64Encode([0, 0, 0, ++count]),
    );
    await security.prepare(own);
    final result = await Future.wait([
      security.sign(input(own), own),
      security.sign(input(own), own),
    ]);
    expect(maximum, 1);
    expect(result.map((v) => base64Decode(v['x-ladon']!).last).toList(), [
      1,
      2,
    ]);
  });
}
