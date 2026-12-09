// SPDX-License-Identifier: GPL-3.0-only
// Primitive vectors from official native instructions with explicitly injected
// synthetic table data, key, IV and input plane. No official table/key is a fixture.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/envelope.dart';
import 'package:hongguo_studio/data/v5/envelope_cipher.dart';

List<List<int>> syntheticTables() => List.generate(4, (table) {
  var state = (0x13579bdf + table * 0x1020304) & 0xffffffff;
  final values = List.generate(256, (i) => i);
  for (var i = 255; i > 0; i--) {
    state = (1664525 * state + 1013904223) & 0xffffffff;
    final j = state % (i + 1);
    final old = values[i];
    values[i] = values[j];
    values[j] = old;
  }
  return values;
});

String hex(List<int> value) =>
    value.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
List<int> unhex(String value) => [
  for (var i = 0; i < value.length; i += 2)
    int.parse(value.substring(i, i + 2), radix: 16),
];

void main() {
  const expected = [
    '4caa44edf1009816f7f72288ccbe15919937e234fca95d2b31f6b96d03e404f0',
    '2e77cf984d0cb080ae245b29d67f06396dd526336cd3a61e2d8c21c1ef3d1a54',
    'f883b1c57a4244e5057aab9b044351a43ada2831a4b6bcc341edf950b196a6e8',
    '9ff297aa6a2174a222c7c962392b7676999b10de17a2001447db58743cd83902',
  ];
  final plane = [...List.generate(31, (i) => (i * 7 + 11) & 255), 1];
  final tables = V5CipherTables.fromSubstitutionTables(syntheticTables());
  V5MedusaCipher cipher(int selector) => V5MedusaCipher(
    key: List.generate(16, (i) => i),
    iv: List.generate(16, (i) => i + 16),
    khronos: 1700000000 + selector,
    tables: tables,
  );

  test('all four cipher modes match controlled native primitive vectors', () {
    for (var selector = 0; selector < 4; selector++) {
      expect(hex(cipher(selector).encryptPlane(plane)), expected[selector]);
    }
    expect(plane, [...List.generate(31, (i) => (i * 7 + 11) & 255), 1]);
  });

  test('cipher owns its key, IV and table bytes', () {
    final key = List.generate(16, (i) => i);
    final iv = List.generate(16, (i) => i + 16);
    final source = syntheticTables();
    final owned = V5MedusaCipher(
      key: key,
      iv: iv,
      khronos: 1700000000,
      tables: V5CipherTables.fromSubstitutionTables(source),
    );
    key[0] ^= 1;
    iv[0] ^= 1;
    source[0][0] ^= 1;
    expect(hex(owned.encryptPlane(plane)), expected[0]);
  });

  test(
    'scattering uses the native plane and preserves all other packet bits',
    () {
      const sourceBits = [6, 5, 3, 4, 2, 7, 1, 0];
      const planeBits = [1, 7, 3, 6, 2, 0, 4, 5];
      final packet = List.generate(300, (i) => (i * 17 + 37) & 255);
      for (var i = 0; i < 31; i++) {
        for (var j = 0; j < 8; j++) {
          final mask = 1 << sourceBits[j];
          packet[i * 8 + j] =
              (packet[i * 8 + j] & ~mask) |
              (((plane[i] >> planeBits[j]) & 1) << sourceBits[j]);
        }
      }
      final before = List.of(packet);
      final output = cipher(2).scatterPacket(packet);
      final native = unhex(expected[2]);
      expect(output[0], native[31]);
      for (var i = 0; i < 248; i++) {
        final j = i & 7, mask = 1 << sourceBits[j];
        expect(output[i + 1] & ~mask, before[i] & ~mask);
        expect(
          (output[i + 1] >> sourceBits[j]) & 1,
          (native[i ~/ 8] >> planeBits[j]) & 1,
        );
      }
      expect(output.sublist(249), before.sublist(248));
      expect(packet, before);
    },
  );

  test('envelope binds message version, timestamp, mode and nonce halves', () {
    final encoded = encodeV5MedusaMessage({
      1: List.generate(16, (i) => i),
      2: 5,
      3: 123,
      10: [0x40, 0x81, 0, 0, 0, 0, 0, 0],
      12: 1700000002,
      13: List.generate(20, (i) => i + 1),
      14: [1, 2, 3, 4, 5, 6],
      24: 'synthetic environment ${'x' * 260}',
    });
    String build(int timestamp) => buildV5MedusaEnvelope(
      encodedMessage: encoded,
      signingKey: List.generate(32, (i) => i),
      khronos: timestamp,
      nonce: 0x12345678,
      packetNonce: 0x23456789,
      tables: tables,
    );
    final framed = build(1700000002);
    final decoded = V5MedusaFrame.decode(framed, khronos: 1700000002);
    expect(decoded.magic, List.generate(16, (i) => i));
    expect(decoded.nonce, 0x12345678);
    expect(decoded.readMode(), [0x40, 0x81]);
    expect(base64Decode(framed).length, encoded.length + 44);
    expect(() => build(1700000003), throwsFormatException);
  });

  test('invalid material, table permutations and cipher input sizes fail', () {
    expect(() => V5CipherTables.fromNative([]), throwsFormatException);
    expect(
      () => V5CipherTables.fromSubstitutionTables(
        List.generate(4, (_) => List.filled(256, 0)),
      ),
      throwsArgumentError,
    );
    expect(() => cipher(0).encryptPlane([]), throwsArgumentError);
    expect(
      () => cipher(0).scatterPacket(List.filled(247, 0)),
      throwsArgumentError,
    );
    expect(
      () => V5MedusaCipher(
        key: [],
        iv: List.filled(16, 0),
        khronos: 1,
        tables: tables,
      ),
      throwsArgumentError,
    );
  });
}
