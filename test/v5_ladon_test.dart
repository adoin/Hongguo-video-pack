import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/ladon.dart';

void main() {
  test('matches two consecutive offline synthetic native signatures', () {
    final signing = V5LadonState();
    expect(
      signing.nextWord(khronos: 1700000000, scratchAddress: 0x6000f770),
      0xe744c64a,
    );
    final second = signing.nextWord(
      khronos: 1700000000,
      scratchAddress: 0x600195c0,
    );
    expect(second, 0x00162b00);
    expect(V5LadonState.encodeWord(second), 'ABYrAA==');
  });
}
