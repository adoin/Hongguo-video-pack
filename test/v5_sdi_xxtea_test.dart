import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/sdi_xxtea.dart';

List<int> hexBytes(String value) => [
  for (var i = 0; i < value.length; i += 2)
    int.parse(value.substring(i, i + 2), radix: 16),
];

void main() {
  // Golden outputs from official native primitive 0x273c78; all inputs/key
  // below are synthetic. The native decryptor also recovered each plaintext.
  const vectors = {
    1: 'cf8986c30ddba91a',
    4: 'ef6df209820a706d',
    5: '9d7d6c3ff5493ce1c52d3112',
    16: 'c154aeca53abe9a3ab10d999fd535ec2a3d87586',
    31: 'd3161f236c25929354f8fdcb92c31b686914a0368bf3a175c4b5e00508dd9110d504e07d',
    60:
        '517428ca03d27fbfa5d0fa5ab5ef28f99ae70b994602ffe9eb9a4b90746b8ba97'
        '016c60e0a781b39e7985d344db68df381ff785536ea13251056c13216579b16',
  };
  final key = ascii.encode('0123456789abcdef');
  final cipher = SdiXxtea(key);
  for (final vector in vectors.entries) {
    test('official synthetic vector length ${vector.key}', () {
      final plaintext = List.generate(vector.key, (i) => i);
      final expected = hexBytes(vector.value);
      expect(cipher.encrypt(plaintext), expected);
      expect(cipher.decrypt(expected), plaintext);
    });
  }

  test('bounded binary payload round trip includes full uint8 values', () {
    final plaintext = List.generate(257, (i) => i & 255);
    expect(cipher.decrypt(cipher.encrypt(plaintext)), plaintext);
  });

  test(
    'malformed lengths and wrong keys fail the native length-trailer check',
    () {
      for (final value in <List<int>>[
        [],
        [1, 2, 3, 4],
        List.filled(9, 1),
      ]) {
        expect(() => cipher.decrypt(value), throwsFormatException);
      }
      final wrongKey = SdiXxtea(ascii.encode('fedcba9876543210'));
      expect(
        () => wrongKey.decrypt(hexBytes(vectors[60]!)),
        throwsFormatException,
      );
      expect(() => cipher.encrypt([]), throwsArgumentError);
      expect(() => cipher.encrypt([-1]), throwsArgumentError);
      expect(() => SdiXxtea(List.filled(16, 0)), throwsArgumentError);
      expect(() => SdiXxtea(key.sublist(1)), throwsArgumentError);
    },
  );
}
