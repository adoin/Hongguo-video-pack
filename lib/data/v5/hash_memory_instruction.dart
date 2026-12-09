// SPDX-License-Identifier: GPL-3.0-only
// Independently observed bit positions and semantics from official handlers.
// Checked with 1,848 synthetic native operand tests and 391 synthetic state
// comparisons. No official bytecode, native instructions, keys or I/O here.

enum V5HashMemoryKind {
  load64,
  store64,
  loadSigned32,
  store32,
  loadUnsigned8,
  store8,
  loadSigned8,
  loadUnsigned16,
  loadWordLeft,
  loadWordRight,
  setLessThanSignedImmediate,
  setLessThanUnsignedImmediate,
}

/// Pure decoder. The eventual interpreter owns bounded virtual memory and
/// instruction fetching; this component cannot access process or host memory.
final class V5HashMemoryInstruction {
  const V5HashMemoryInstruction._(
    this.operation,
    this.kind,
    this.baseRegister,
    this.valueRegister,
    this.offset,
    this.accessBytes,
  );

  final int operation;
  final V5HashMemoryKind kind;
  final int baseRegister;

  /// Source register for stores; destination for loads and comparisons.
  final int valueRegister;

  /// Signed 16-bit displacement, or signed immediate for the two comparisons.
  final int offset;

  /// Width of the memory access. Comparisons perform no memory access.
  final int accessBytes;

  factory V5HashMemoryInstruction.decode(int word) {
    if (word < 0 || word > 0xffffffff) {
      throw ArgumentError('Expected unsigned 32-bit word');
    }
    final operation = word & 63;
    final layout = _layouts[operation];
    if (layout == null) throw UnsupportedError('Unverified memory operation');
    final raw = _gather(word, layout.immediate);
    return V5HashMemoryInstruction._(
      operation,
      layout.kind,
      _gather(word, layout.base),
      _gather(word, layout.value),
      raw >= 0x8000 ? raw - 0x10000 : raw,
      layout.bytes,
    );
  }

  bool get isStore => switch (kind) {
    V5HashMemoryKind.store64 ||
    V5HashMemoryKind.store32 ||
    V5HashMemoryKind.store8 => true,
    _ => false,
  };

  bool get isComparison => operation == 55 || operation == 33;
  bool get isMergedLoad => operation == 47 || operation == 63;

  /// Both comparison operations sign-extend the immediate to 64 bits first.
  /// Opcode 33 then compares unsigned, rather than zero-extending the imm16.
  BigInt comparisonResult(BigInt source) {
    _checkUint64(source);
    final immediate = BigInt.from(offset);
    final result = switch (kind) {
      V5HashMemoryKind.setLessThanSignedImmediate =>
        source.toSigned(64) < immediate,
      V5HashMemoryKind.setLessThanUnsignedImmediate =>
        source < immediate.toUnsigned(64),
      _ => throw StateError('This instruction is not an immediate comparison'),
    };
    return result ? BigInt.one : BigInt.zero;
  }

  /// Combines one little-endian aligned 32-bit word with the previous register
  /// value. The result is sign-extended from 32 to 64 bits. Callers must first
  /// validate the aligned memory access and supply address & 3 as byteOffset.
  BigInt mergeWord({
    required int alignedWord,
    required BigInt previousValue,
    required int byteOffset,
  }) {
    _checkUint64(previousValue);
    if (alignedWord < 0 ||
        alignedWord > 0xffffffff ||
        byteOffset < 0 ||
        byteOffset > 3) {
      throw ArgumentError('Invalid unaligned word merge inputs');
    }
    final previous = previousValue.toUnsigned(32).toInt();
    final shift = byteOffset * 8;
    final int result;
    if (operation == 47) {
      result = byteOffset == 3
          ? alignedWord
          : (previous & (0xffffff >> shift)) |
                ((alignedWord << (24 - shift)) & 0xffffffff);
    } else if (operation == 63) {
      result = byteOffset == 0
          ? alignedWord
          : (previous & ((0xffffffff << (32 - shift)) & 0xffffffff)) |
                (alignedWord >> shift);
    } else {
      throw StateError('This instruction is not a merged word load');
    }
    return BigInt.from(result).toSigned(32).toUnsigned(64);
  }
}

final _uint64Limit = (BigInt.one << 64) - BigInt.one;
void _checkUint64(BigInt value) {
  if (value.isNegative || value > _uint64Limit) {
    throw ArgumentError('Expected unsigned 64-bit register');
  }
}

int _gather(int word, List<int> positions) {
  var value = 0;
  for (var bit = 0; bit < positions.length; bit++) {
    value |= ((word >> positions[bit]) & 1) << bit;
  }
  return value;
}

class _Layout {
  const _Layout(this.kind, this.bytes, this.base, this.value, this.immediate);
  final V5HashMemoryKind kind;
  final int bytes;
  final List<int> base, value, immediate;
}

// Each list gives instruction bit positions, low output bit first. Together
// base/value/immediate cover all 26 non-opcode bits exactly once.
const _layouts = <int, _Layout>{
  24: _Layout(
    V5HashMemoryKind.load64,
    8,
    [22, 23, 24, 25, 31],
    [27, 28, 29, 30, 21],
    [6, 7, 8, 9, 10, 16, 17, 18, 19, 20, 11, 12, 13, 14, 15, 26],
  ),
  26: _Layout(
    V5HashMemoryKind.store64,
    8,
    [22, 23, 24, 25, 31],
    [27, 28, 29, 30, 21],
    [16, 17, 18, 19, 20, 11, 12, 13, 14, 15, 6, 7, 8, 9, 10, 26],
  ),
  1: _Layout(
    V5HashMemoryKind.loadSigned32,
    4,
    [12, 13, 14, 15, 31],
    [17, 18, 19, 20, 11],
    [21, 22, 23, 24, 25, 6, 7, 8, 9, 10, 26, 27, 28, 29, 30, 16],
  ),
  22: _Layout(
    V5HashMemoryKind.store32,
    4,
    [17, 18, 19, 20, 31],
    [27, 28, 29, 30, 16],
    [11, 12, 13, 14, 15, 21, 22, 23, 24, 25, 6, 7, 8, 9, 10, 26],
  ),
  40: _Layout(
    V5HashMemoryKind.loadUnsigned8,
    1,
    [22, 23, 24, 25, 31],
    [12, 13, 14, 15, 21],
    [16, 17, 18, 19, 20, 26, 27, 28, 29, 30, 6, 7, 8, 9, 10, 11],
  ),
  16: _Layout(
    V5HashMemoryKind.store8,
    1,
    [22, 23, 24, 25, 31],
    [27, 28, 29, 30, 21],
    [16, 17, 18, 19, 20, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 26],
  ),
  61: _Layout(
    V5HashMemoryKind.loadSigned8,
    1,
    [22, 23, 24, 25, 31],
    [27, 28, 29, 30, 21],
    [16, 17, 18, 19, 20, 11, 12, 13, 14, 15, 6, 7, 8, 9, 10, 26],
  ),
  31: _Layout(
    V5HashMemoryKind.loadUnsigned16,
    2,
    [7, 8, 9, 10, 31],
    [12, 13, 14, 15, 6],
    [16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 11],
  ),
  47: _Layout(
    V5HashMemoryKind.loadWordLeft,
    4,
    [12, 13, 14, 15, 31],
    [22, 23, 24, 25, 11],
    [16, 17, 18, 19, 20, 6, 7, 8, 9, 10, 26, 27, 28, 29, 30, 21],
  ),
  63: _Layout(
    V5HashMemoryKind.loadWordRight,
    4,
    [27, 28, 29, 30, 31],
    [22, 23, 24, 25, 26],
    [6, 7, 8, 9, 10, 16, 17, 18, 19, 20, 11, 12, 13, 14, 15, 21],
  ),
  55: _Layout(
    V5HashMemoryKind.setLessThanSignedImmediate,
    0,
    [12, 13, 14, 15, 31],
    [27, 28, 29, 30, 11],
    [6, 7, 8, 9, 10, 21, 22, 23, 24, 25, 16, 17, 18, 19, 20, 26],
  ),
  33: _Layout(
    V5HashMemoryKind.setLessThanUnsignedImmediate,
    0,
    [17, 18, 19, 20, 31],
    [22, 23, 24, 25, 16],
    [11, 12, 13, 14, 15, 6, 7, 8, 9, 10, 26, 27, 28, 29, 30, 21],
  ),
};
