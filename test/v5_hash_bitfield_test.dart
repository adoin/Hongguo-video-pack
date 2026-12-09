import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/hash_bitfield.dart';

void main() {
  test('64-bit bit extraction preserves unsigned high-bit inputs', () {
    final r = List.filled(32, BigInt.zero);
    r[2] = BigInt.parse('fedcba9876543210', radix: 16);
    V5HashBitField.decode(
      4 | (11 << 6) | (8 << 12) | (15 << 17) | (2 << 22) | (3 << 27),
    ).apply(r);
    expect(r[3], BigInt.from(0x5432));
  });
  test('full-width signed extraction ignores the unused shift field', () {
    final r = List.filled(32, BigInt.zero);
    r[2] = BigInt.from(0x80000001);
    V5HashBitField.decode(
      4 | (22 << 6) | (2 << 12) | (9 << 17) | (31 << 22) | (3 << 27),
    ).apply(r);
    expect(r[3], BigInt.parse('ffffffff80000001', radix: 16));
    expect(() => V5HashBitField.decode(4), throwsUnsupportedError);
  });
}
