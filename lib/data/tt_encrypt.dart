import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart';

/// TTEncrypt registration envelope: random seed, SHA-512 and AES-128-CBC.
/// Uses the same public protocol salt as the media-address adapter.
Uint8List encodeVisitorRegistration(List<int> json, {List<int>? seed}) {
  final random = Random.secure();
  final entropy = seed ?? List.generate(32, (_) => random.nextInt(256));
  if (entropy.length != 32) throw ArgumentError('Seed must contain 32 bytes');
  final compressed = gzip.encode(json);
  compressed.setRange(0, 10, [31, 139, 8, 0, 0, 0, 0, 0, 0, 0]);
  const salt =
      '4dd4c2e6b83162090e52b3c7a6733ba41cb2462b829ab58a196b39db57177524'
      'f49baf7f08e8d68d26a72e37c1a95a2f1f05a51892aef2949732b62a38aadd58';
  final hash = sha512.convert([
    ...sha512.convert(entropy).bytes,
    for (var i = 0; i < salt.length; i += 2)
      int.parse(salt.substring(i, i + 2), radix: 16),
  ]).bytes;
  final plain = <int>[...sha512.convert(compressed).bytes, ...compressed];
  final pad = 16 - plain.length % 16;
  plain.addAll(List.filled(pad, pad));
  final cipher = CBCBlockCipher(AESEngine())
    ..init(
      true,
      ParametersWithIV(
        KeyParameter(Uint8List.fromList(hash.sublist(0, 16))),
        Uint8List.fromList(hash.sublist(16, 32)),
      ),
    );
  final encrypted = Uint8List(plain.length);
  final bytes = Uint8List.fromList(plain);
  for (var at = 0; at < bytes.length; at += 16) {
    cipher.processBlock(bytes, at, encrypted, at);
  }
  return Uint8List.fromList([
    0x74,
    0x63,
    0x05,
    0x10,
    0,
    0,
    ...entropy,
    ...encrypted,
  ]);
}
