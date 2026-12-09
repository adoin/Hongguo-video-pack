// SPDX-License-Identifier: GPL-3.0-only
// Independently decoded immediate arithmetic. No memory access, host calls,
// native code execution, SDK material, or complete signing behavior.

final class V5HashImmediate {
  const V5HashImmediate._(
    this.operation,
    this.source,
    this.destination,
    this.value,
  );

  final int operation;
  final int source;
  final int destination;
  final int value;

  factory V5HashImmediate.decode(int word) {
    if (word < 0 || word > 0xffffffff) {
      throw ArgumentError.value(word, 'word', 'Expected unsigned 32-bit word');
    }
    final operation = word & 63;
    int signed16(int n) => n >= 0x8000 ? n - 0x10000 : n;
    final shared =
        ((word >> 16) & 31) |
        ((word >> 21) & 0x3e0) |
        ((word << 4) & 0x7c00) |
        ((word >> 6) & 0x8000);
    return switch (operation) {
      15 => V5HashImmediate._(
        operation,
        ((word >> 22) & 15) | ((word >> 27) & 16),
        (word >> 17) & 31,
        signed16(
          ((word >> 6) & 1023) |
              ((word >> 16) & 0x7c00) |
              ((word >> 1) & 0x8000),
        ),
      ),
      52 => V5HashImmediate._(
        operation,
        0,
        ((word >> 22) & 15) | ((word >> 7) & 16),
        shared,
      ),
      53 => V5HashImmediate._(
        operation,
        ((word >> 12) & 15) | ((word >> 27) & 16),
        ((word >> 22) & 15) | ((word >> 7) & 16),
        shared,
      ),
      48 => V5HashImmediate._(
        operation,
        (word >> 27) & 31,
        (word >> 22) & 31,
        ((word >> 16) & 31) | ((word >> 1) & 0x7fe0) | ((word >> 6) & 0x8000),
      ),
      6 => V5HashImmediate._(
        operation,
        ((word >> 12) & 15) | ((word >> 27) & 16),
        ((word >> 17) & 15) | ((word >> 7) & 16),
        ((word >> 6) & 31) | ((word >> 16) & 0x7fe0) | ((word >> 1) & 0x8000),
      ),
      59 => V5HashImmediate._(
        operation,
        ((word >> 17) & 15) | ((word >> 27) & 16),
        ((word >> 7) & 15) | ((word >> 12) & 16),
        signed16(
          ((word >> 21) & 31) |
              ((word >> 6) & 0x3e0) |
              ((word >> 16) & 0x7c00) |
              ((word << 9) & 0x8000),
        ),
      ),
      _ => throw UnsupportedError('Unverified immediate operation'),
    };
  }

  void apply(List<BigInt> registers) {
    final mask = (BigInt.one << 64) - BigInt.one;
    if (registers.length != 32 ||
        registers.any((r) => r.isNegative || r > mask)) {
      throw ArgumentError('Invalid arithmetic register state');
    }
    final immediate = BigInt.from(value);
    final sourceValue = registers[source];
    final result = switch (operation) {
      15 => sourceValue + immediate,
      52 => (immediate << 16).toSigned(32),
      53 => sourceValue & immediate,
      48 => sourceValue | immediate,
      6 => sourceValue ^ immediate,
      59 => sourceValue.toSigned(32) + immediate,
      _ => throw StateError('Invalid immediate operation'),
    };
    registers[destination] = result & mask;
  }
}
