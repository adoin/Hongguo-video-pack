// SPDX-License-Identifier: GPL-3.0-only
// Independent bounded relative-branch decoder; no instruction fetching or I/O.

final class V5HashBranch {
  const V5HashBranch._(this.left, this.right, this.offset, this.whenEqual);

  final int left, right, offset;
  final bool whenEqual;

  factory V5HashBranch.decode(int word) {
    if (word < 0 || word > 0xffffffff) {
      throw ArgumentError('Expected unsigned 32-bit word');
    }
    final op = word & 63;
    int signed16(int n) => n >= 0x8000 ? n - 0x10000 : n;
    return switch (op) {
      45 => V5HashBranch._(
        ((word >> 22) & 15) | ((word >> 27) & 16),
        ((word >> 7) & 15) | ((word >> 17) & 16),
        signed16(
          ((word >> 16) & 31) |
              ((word >> 21) & 0x3e0) |
              ((word >> 1) & 0x7c00) |
              ((word << 9) & 0x8000),
        ),
        true,
      ),
      20 => V5HashBranch._(
        ((word >> 12) & 15) | ((word >> 27) & 16),
        (word >> 7) & 31,
        signed16(
          ((word >> 26) & 31) |
              ((word >> 16) & 0x3e0) |
              ((word >> 6) & 0x7c00) |
              ((word << 9) & 0x8000),
        ),
        false,
      ),
      _ => throw UnsupportedError('Unverified branch operation'),
    };
  }

  int nextOffset({
    required int currentOffset,
    required List<BigInt> registers,
    required int programLength,
  }) {
    final maximum = (BigInt.one << 64) - BigInt.one;
    if (registers.length != 32 ||
        registers.any((r) => r.isNegative || r > maximum) ||
        currentOffset < 0 ||
        currentOffset % 4 != 0 ||
        currentOffset + 4 > programLength) {
      throw ArgumentError('Invalid branch state');
    }
    final matches = registers[left] == registers[right];
    final next = currentOffset + 4 + (matches == whenEqual ? offset * 4 : 0);
    if (next < 0 || next >= programLength || next % 4 != 0) {
      throw const FormatException('Branch outside bounded program');
    }
    return next;
  }
}
