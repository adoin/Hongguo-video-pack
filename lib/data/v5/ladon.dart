// SPDX-License-Identifier: GPL-3.0-only
import 'dart:convert';
import 'dart:typed_data';

/// Carries the previous Ladon word for one signing context. The native
/// calculation combines the request time with a local scratch buffer address.
/// Callers provide an address from their own virtual signing context.
final class V5LadonState {
  int _previous = 0;

  int nextWord({required int khronos, required int scratchAddress}) {
    if (khronos < 0 || khronos > 0xffffffff || scratchAddress < 0) {
      throw ArgumentError('Invalid Ladon input');
    }
    final mixed = (khronos ^ scratchAddress ^ 0x0b274a14) & 0x0fffffff;
    final word = ((mixed << 4) | 0xa) ^ _previous;
    _previous = word;
    return word;
  }

  static String encodeWord(int word) {
    if (word < 0 || word > 0xffffffff) {
      throw ArgumentError('Invalid Ladon word');
    }
    final bytes = ByteData(4)..setUint32(0, word, Endian.big);
    return base64Encode(bytes.buffer.asUint8List());
  }
}
