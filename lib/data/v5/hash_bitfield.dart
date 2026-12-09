// SPDX-License-Identifier: GPL-3.0-only
// Independent bit extraction rules, verified against synthetic native states.

final class V5HashBitField {
  const V5HashBitField._(
    this.source,
    this.destination,
    this.shift,
    this.width,
    this.signed32,
  );
  final int source, destination, shift, width;
  final bool signed32;

  factory V5HashBitField.decode(int word) {
    if (word < 0 || word > 0xffffffff || (word & 63) != 4) {
      throw ArgumentError('Expected bit-field instruction');
    }
    final a = (word >> 12) & 31, b = (word >> 17) & 31;
    final c = (word >> 22) & 31, d = (word >> 27) & 31;
    return switch ((word >> 6) & 63) {
      11 => V5HashBitField._(c, d, a, b + 1, false),
      22 => V5HashBitField._(a, d, c == 31 ? 0 : b, c + 1, true),
      _ => throw UnsupportedError('Unverified bit-field operation'),
    };
  }

  void apply(List<BigInt> registers) {
    final mask = (BigInt.one << 64) - BigInt.one;
    if (registers.length != 32 ||
        registers.any((r) => r.isNegative || r > mask)) {
      throw ArgumentError('Invalid arithmetic register state');
    }
    final input = signed32
        ? registers[source].toUnsigned(32)
        : registers[source];
    final value = (input >> shift) & ((BigInt.one << width) - BigInt.one);
    registers[destination] = (signed32 ? value.toSigned(32) : value) & mask;
  }
}
