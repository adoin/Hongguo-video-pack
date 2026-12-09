import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/sdi_envelope.dart';
import 'package:hongguo_studio/data/v5/wire.dart';

void main() {
  // Synthetic ciphertext only. No official device data or captured tickets.
  test('SDI request uses confirmed tags and ZigZag milliseconds', () {
    final input = Uint8List.fromList([0xaa, 0xbb]);
    final value = SdiRequestEnvelope(
      encryptedPayload: input,
      payloadKind: 2,
      createdAt: DateTime.fromMillisecondsSinceEpoch(150, isUtc: true),
    );
    input[0] = 0;
    expect(value.encode(), [
      0x08,
      0xc4,
      0x90,
      0x80,
      0x82,
      0x04,
      0x10,
      0x02,
      0x18,
      0x02,
      0x22,
      0x02,
      0xaa,
      0xbb,
      0x28,
      0xac,
      0x02,
    ]);
    final copy = value.encryptedPayload;
    copy[1] = 0;
    expect(value.encryptedPayload, [0xaa, 0xbb]);
  });

  test(
    'response parses confirmed header without claiming internal success',
    () {
      final body = <int>[
        0x08,
        0xa4,
        0x8c,
        0x90,
        0x81,
        0x04,
        0x10,
        0x02,
        0x28,
        0x02,
        0x32,
        0x02,
        0x12,
        0x34,
      ];
      final response = SdiResponseEnvelope.decode(httpStatus: 200, body: body);
      expect(response.payloadKind, 2);
      expect(response.encryptedPayload, [0x12, 0x34]);
      body[12] = 0;
      final copy = response.encryptedPayload;
      copy[0] = 0;
      expect(response.encryptedPayload, [0x12, 0x34]);
    },
  );

  List<int> response({
    int magic = SdiResponseEnvelope.magic,
    int version = 1,
    int field5 = 2,
    List<int> payload = const [1],
    bool duplicate = false,
  }) {
    final w = WireWriter()
      ..signed(1, BigInt.from(magic))
      ..signed(2, BigInt.from(version))
      ..number(5, field5)
      ..bytes(6, payload);
    if (duplicate) w.bytes(6, [2]);
    return w.finish();
  }

  test('unknown payload enum stays unsigned and does not imply success', () {
    final result = SdiResponseEnvelope.decode(
      httpStatus: 200,
      body: response(field5: 7),
    );
    expect(result.payloadKind, 7);
  });

  test('HTTP errors and incomplete or ambiguous envelopes fail closed', () {
    for (final body in [
      <int>[],
      [8, 0x80],
      response(magic: 42),
      response(version: 2),
      response(payload: []),
      response(duplicate: true),
      List<int>.filled(SdiResponseEnvelope.maximumBodyBytes + 1, 0),
    ]) {
      expect(
        () => SdiResponseEnvelope.decode(httpStatus: 200, body: body),
        throwsA(isA<SdiEnvelopeFailure>()),
      );
    }
    expect(
      () => SdiResponseEnvelope.decode(httpStatus: 429, body: response()),
      throwsA(
        isA<SdiEnvelopeFailure>().having((e) => e.httpStatus, 'status', 429),
      ),
    );
  });

  test('request rejects empty, oversized and invalid byte payloads', () {
    for (final payload in [
      <int>[],
      [-1],
      [256],
      List<int>.filled(65001, 0),
    ]) {
      expect(
        () => SdiRequestEnvelope(
          encryptedPayload: payload,
          payloadKind: 2,
          createdAt: DateTime.fromMillisecondsSinceEpoch(0),
        ),
        throwsArgumentError,
      );
    }
  });
}
