// SPDX-License-Identifier: GPL-3.0-only
// Independently derived from official native instruction semantics and checked
// against synthetic execution traces. This is only the arithmetic component;
// it cannot execute native code, perform I/O, or produce a complete signature.

final _wordMask = (BigInt.one << 64) - BigInt.one;
final _doubleWordMask = (BigInt.one << 32) - BigInt.one;

/// Applies a decoded arithmetic operation to caller-owned 64-bit registers.
///
/// Operands a/b/c/d are decoded register indices or immediate fields. The
/// decoder, control flow and memory operations are intentionally separate.
void applyV5HashArithmetic({
  required int operation,
  required int a,
  required int b,
  required int c,
  required int d,
  required List<BigInt> registers,
}) {
  if (registers.length != 32 ||
      [a, b, c, d].any((i) => i < 0 || i > 31) ||
      registers.any((v) => v.isNegative || v > _wordMask)) {
    throw ArgumentError('Invalid arithmetic register state');
  }
  final r = registers;
  BigInt signed32(BigInt value) => value.toSigned(32);
  int shiftCount(BigInt value, int mask) => (value & BigInt.from(mask)).toInt();
  BigInt rotate(BigInt value, int count, int width) {
    final mask = (BigInt.one << width) - BigInt.one;
    final n = count % width;
    final word = value & mask;
    return ((word >> n) | (word << (width - n))) & mask;
  }

  final (destination, result) = switch (operation) {
    0 => (a, signed32(r[b]) >> d),
    3 => (b, signed32(r[d] << c)),
    7 when d.isOdd => ((d & 30) | (a & 1), signed32(rotate(r[b], c, 32))),
    7 => (b, signed32((r[a] & _doubleWordMask) >> ((d & 30) | (c & 1)))),
    10 => (a, r[c] & r[d]),
    12 => (c, r[d] << (32 + a)),
    14 => (b, r[a] + r[c]),
    16 => (a, r[b] - r[d]),
    18 when a.isEven => (
      c,
      signed32(
        (r[(a & 30) | (d & 1)] & _doubleWordMask) >> shiftCount(r[b], 31),
      ),
    ),
    23 => (a, r[b] << c),
    29 => (d, r[a] ^ r[b]),
    32 => (d, r[b] != BigInt.zero ? r[c] : r[d]),
    33 when d.isOdd => (a, rotate(r[c], b, 64)),
    33 => (a, r[(d & 30) | (c & 1)] >> b),
    34 => (a, signed32(r[d] << shiftCount(r[c], 31))),
    38 when d.isOdd => ((d & 30) | (b & 1), rotate(r[c], 32 + a, 64)),
    38 => (a, r[c] >> (32 + b)),
    43 => (a, r[c].toSigned(64) < r[d].toSigned(64) ? BigInt.one : BigInt.zero),
    44 => (a, r[c] | r[d]),
    45 when a.isOdd => (b, rotate(r[d], shiftCount(r[c], 63), 64)),
    45 => (d, r[(a & 30) | (b & 1)] >> shiftCount(r[c], 63)),
    46 => (c, signed32(r[b] - r[a])),
    48 => (c, ~(r[a] | r[d])),
    51 => (a, signed32(r[c] + r[d])),
    54 => (b, r[a] < r[d] ? BigInt.one : BigInt.zero),
    58 => (c, r[b] << shiftCount(r[a], 63)),
    _ => throw UnsupportedError('Unverified arithmetic operation'),
  };
  registers[destination] = result & _wordMask;
}
