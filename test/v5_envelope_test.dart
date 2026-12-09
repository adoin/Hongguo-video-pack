// SPDX-License-Identifier: GPL-3.0-only
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/envelope.dart';

void main() {
  test(
    'license sign key derivation and transform match GPL synthetic vector',
    () {
      final key = deriveV5MedusaMessageKey(
        signingKey: List.generate(32, (i) => i),
        nonce: 0x12345678,
      );
      String hex(List<int> value) =>
          value.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
      expect(
        hex(key),
        '88b8676e700a0937dfe804ab8f7aa7b482f0d2a147ea1d80b20db8320423649c',
      );
      final message = List.generate(64, (i) => i);
      expect(
        hex(transformV5MedusaMessage(message: message, derivedKey: key)),
        'b3b9152c5720fda4aa08fd4e406ef4a29dad0f7037df6659ced2b3de9260baa6'
        'e79cc83592fff20dd86e6c0473cdeec3de58133380083f7e9ea5bca77d9d8acb',
      );
      expect(message, List.generate(64, (i) => i));
      expect(
        () => deriveV5MedusaMessageKey(signingKey: [], nonce: 1),
        throwsArgumentError,
      );
      expect(
        () => transformV5MedusaMessage(message: [], derivedKey: key),
        throwsArgumentError,
      );
    },
  );

  test('29-field schema matches official native packer synthetic vector', () {
    final encoded = encodeV5MedusaMessage({
      1: List.generate(16, (i) => i),
      2: 5,
      3: -123,
      4: '8662',
      5: 'synthetic-device',
      9: 0x040a0300,
      10: [0x40, 0x81, 0, 0, 0, 0, 0, 0],
      12: 1700000000,
      13: List.generate(20, (i) => i),
      14: [1, 2, 3, 4, 5, 6],
      17: 1700000000,
      27: utf8.encode('synthetic'),
      29: 0xffffffff,
    });
    expect(
      encoded.map((v) => v.toRadixString(16).padLeft(2, '0')).join(),
      '0a10000102030405060708090a0b0c0d0e0f100a18f501220438363632'
      '2a1073796e7468657469632d64657669636548808cd040520840810000'
      '000000006080c49fd50c6a14000102030405060708090a0b0c0d0e0f10'
      '1112137206010203040506880180c49fd50cda010973796e746865746963'
      'e801ffffffff0f',
    );
  });

  test('schema rejects unknown fields, wrong types and integer overflow', () {
    for (final fields in <Map<int, Object>>[
      {30: 1},
      {3: 0x80000000},
      {29: -1},
      {4: 8662},
      {
        13: [256],
      },
      {
        23: [0xff],
      },
    ]) {
      expect(
        () => encodeV5MedusaMessage(fields),
        throwsA(anyOf(isA<ArgumentError>(), isA<FormatException>())),
      );
    }
    expect(encodeV5MedusaMessage({2: 0, 4: '', 13: <int>[]}), isEmpty);
    expect(encodeV5MedusaMessage({23: <int>[]}), [0xba, 1, 0]);
  });

  V5MedusaFrame syntheticFrame() {
    final mixed = mixV5MedusaOuter(
      transformedMessage: List.generate(300, (i) => i & 255),
      mode: [0x40, 0x81],
      nonce: 0x12345678,
    );
    return V5MedusaFrame(
      khronos: 1700000000,
      nonce: 0x12345678,
      magic: List.generate(16, (i) => i),
      // Cipher byte + nine opaque packet header bytes. This is a synthetic
      // frame to verify framing only; it is not a usable Medusa signature.
      scatteredPacket: [0xf0, ...List.filled(9, 0), ...mixed],
    );
  }

  test(
    'outer frame preserves nonce halves, timestamp words and mode trailer',
    () {
      final frame = syntheticFrame();
      final encoded = frame.encode();
      final bytes = base64Decode(encoded);
      expect(bytes.sublist(0, 4), [5, 241, 83, 101]);
      expect(bytes.sublist(20, 24), [0x78, 0x56, 0, 1]);
      expect(bytes.sublist(bytes.length - 2), [0x34, 0x12]);
      final decoded = V5MedusaFrame.decode(encoded, khronos: 1700000000);
      expect(decoded.nonce, 0x12345678);
      expect(decoded.magic, List.generate(16, (i) => i));
      expect(decoded.readMode(), [0x40, 0x81]);
      expect(decoded.encode(), encoded);
      expect(() => decoded.magic[0] = 0, throwsUnsupportedError);
    },
  );

  test(
    'outer frame rejects wrong timestamp, short packet and invalid trailer',
    () {
      final encoded = syntheticFrame().encode();
      expect(
        () => V5MedusaFrame.decode(encoded, khronos: 1700000001),
        throwsFormatException,
      );
      expect(
        () => V5MedusaFrame(
          khronos: 1,
          nonce: 2,
          magic: List.filled(16, 0),
          scatteredPacket: [],
        ),
        throwsArgumentError,
      );
      final corrupt = base64Decode(encoded);
      corrupt[corrupt.length - 5] ^= 1;
      final decoded = V5MedusaFrame.decode(
        base64Encode(corrupt),
        khronos: 1700000000,
      );
      expect(decoded.readMode, throwsFormatException);
    },
  );
}
