// SPDX-License-Identifier: GPL-3.0-only
// Independent implementation of Wheeler/Needham's corrected Block TEA.
// The length trailer and key truncation were verified against the official
// native primitives at 0x273c78 / 0x273e48 using synthetic inputs only.
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// One cipher primitive present in the SDK, with no implicit selection policy.
///
/// A caller must establish the real configuration's cipher and key source.
/// Observing this primitive under a synthetic configuration does not establish
/// that every real SDI exchange uses it. This cipher provides no authentication.
class SdiXxtea {
  SdiXxtea(List<int> key) : _key = _validatedKey(key);

  /// An observed native branch hashes its supplied seed to lowercase MD5 hex
  /// and uses the first sixteen ASCII bytes as the XXTEA key. This does not
  /// supply or infer the seed, or select that branch for a real installation.
  factory SdiXxtea.fromMd5Seed(List<int> seed) {
    if (seed.isEmpty ||
        seed.length > maximumBytes ||
        seed.any((value) => value < 0 || value > 255)) {
      throw ArgumentError('Invalid SDI key seed');
    }
    return SdiXxtea(
      ascii.encode(md5.convert(seed).toString().substring(0, 16)),
    );
  }

  static const maximumBytes = 65536;
  static const _mask = 0xffffffff;
  static const _delta = 0x9e3779b9;
  final Uint32List _key;

  Uint8List encrypt(List<int> plaintext) {
    if (plaintext.isEmpty ||
        plaintext.length > maximumBytes - 4 ||
        plaintext.any((value) => value < 0 || value > 255)) {
      throw ArgumentError('Invalid SDI plaintext length or bytes');
    }
    final count = (plaintext.length + 3) ~/ 4;
    final words = _words(plaintext, count + 1);
    words[count] = plaintext.length;
    var previous = words.last;
    var sum = 0;
    for (var round = 0; round < 6 + 52 ~/ words.length; round++) {
      sum = (sum + _delta) & _mask;
      final selector = (sum >> 2) & 3;
      for (var index = 0; index < words.length; index++) {
        final next = words[(index + 1) % words.length];
        previous =
            (words[index] +
                _mix(previous, next, sum, _key[(index & 3) ^ selector])) &
            _mask;
        words[index] = previous;
      }
    }
    return _bytes(words);
  }

  Uint8List decrypt(List<int> ciphertext) {
    if (ciphertext.length < 8 ||
        ciphertext.length > maximumBytes ||
        ciphertext.length % 4 != 0 ||
        ciphertext.any((value) => value < 0 || value > 255)) {
      throw const FormatException('Invalid SDI XXTEA ciphertext');
    }
    final words = _words(ciphertext, ciphertext.length ~/ 4);
    var following = words.first;
    var sum = ((6 + 52 ~/ words.length) * _delta) & _mask;
    while (sum != 0) {
      final selector = (sum >> 2) & 3;
      for (var index = words.length - 1; index >= 0; index--) {
        final previous = words[(index + words.length - 1) % words.length];
        following =
            (words[index] -
                _mix(previous, following, sum, _key[(index & 3) ^ selector])) &
            _mask;
        words[index] = following;
      }
      sum = (sum - _delta) & _mask;
    }
    final length = words.last;
    final capacity = ciphertext.length - 4;
    if (length < capacity - 3 || length > capacity) {
      throw const FormatException('Invalid SDI XXTEA length trailer');
    }
    return Uint8List.sublistView(_bytes(words), 0, length);
  }

  static int _mix(int previous, int next, int sum, int key) =>
      (((previous >> 5) ^ (next << 2)) + ((next >> 3) ^ (previous << 4))) ^
      ((sum ^ next) + (key ^ previous));

  static Uint32List _validatedKey(List<int> value) {
    // The native routine treats an embedded zero as the end of its key string.
    // The observed MD5-hex branch has sixteen nonzero bytes; require this here
    // instead of silently accepting a different key from the caller's input.
    if (value.length != 16 || value.any((byte) => byte < 1 || byte > 255)) {
      throw ArgumentError('SDI XXTEA requires sixteen nonzero key bytes');
    }
    return _words(value, 4);
  }

  static Uint32List _words(List<int> bytes, int count) {
    final words = Uint32List(count);
    for (var at = 0; at < bytes.length; at++) {
      words[at ~/ 4] |= bytes[at] << ((at % 4) * 8);
    }
    return words;
  }

  static Uint8List _bytes(Uint32List words) {
    final output = Uint8List(words.length * 4);
    final data = ByteData.sublistView(output);
    for (var at = 0; at < words.length; at++) {
      data.setUint32(at * 4, words[at], Endian.little);
    }
    return output;
  }
}
