import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/wire.dart';

void main() {
  test('official protobuf encoding examples and full uint64 width', () {
    final w = WireWriter()
      ..number(1, 150)
      ..string(2, 'testing');
    expect(w.finish(), [0x08, 0x96, 0x01, 0x12, 0x07, ...'testing'.codeUnits]);
    final maximum = (BigInt.one << 64) - BigInt.one;
    final large = WireWriter()..uint(1, maximum);
    expect(large.finish(), [8, ...List.filled(9, 255), 1]);
    expect(WireMessage.decode(large.finish()).required(1, 0).integer, maximum);
  });

  test(
    'negative sint and empty fields remain distinguishable from absent fields',
    () {
      final w = WireWriter()
        ..signed(1, BigInt.from(-500))
        ..bytes(2, []);
      expect(w.finish(), [8, 0xe7, 7, 0x12, 0]);
      final decoded = WireMessage.decode(w.finish());
      expect(decoded.required(2, 2).bytes, isEmpty);
      expect(decoded.optional(3, 2), isNull);
    },
  );

  test('bounded decoder rejects truncation and overflowing values', () {
    for (final value in <List<int>>[
      [8, 128],
      [8, ...List.filled(10, 255)],
      [0],
      [0x12, 3, 1],
      [0x0d, 1],
      [0x09, 1],
      [0x0b],
    ]) {
      expect(() => WireMessage.decode(value), throwsFormatException);
    }
    expect(
      () => WireMessage.decode([0x12, 2, 0, 0], limit: 3),
      throwsFormatException,
    );
  });

  test('schema consumers reject duplicate or mistyped critical fields', () {
    final w = WireWriter()
      ..number(1, 1)
      ..number(1, 2)
      ..fixed(2, Uint8List.fromList([1, 2, 3, 4]));
    final message = WireMessage.decode(w.finish());
    expect(() => message.required(1, 0), throwsFormatException);
    expect(() => message.required(2, 0), throwsFormatException);
    expect(message.required(2, 5).bytes, [1, 2, 3, 4]);
  });
}
