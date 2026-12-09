// SPDX-License-Identifier: GPL-3.0-only
// Independently reconstructed from official 7.4.3.32 native execution, with
// synthetic plaintext/ciphertext and S-box-read comparisons for all four modes.
// APK tables and license keys are supplied as verified material, not bundled.
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'apk_materials.dart';
import 'envelope.dart';
import 'wire.dart';

const _sourceBits = [6, 5, 3, 4, 2, 7, 1, 0];
const _planeBits = [1, 7, 3, 6, 2, 0, 4, 5];
const _initialWords = [0xbbb5de72, 0xd4638d5b, 0x92a5f73b, 0x89f8a1c9];
const _keyColumns = [
  [2, 0, 3, 1],
  [1, 3, 2, 0],
  [3, 2, 1, 0],
  [2, 3, 1, 0],
];
const _firstRoundOrder = [
  [6, 8, 7, 13, 10, 0, 3, 5, 2, 12, 11, 9, 14, 4, 15, 1],
  [9, 11, 2, 4, 1, 7, 6, 12, 5, 3, 14, 8, 13, 15, 10, 0],
  [15, 2, 5, 12, 3, 14, 1, 8, 7, 10, 13, 4, 11, 6, 9, 0],
  [2, 3, 5, 8, 10, 11, 1, 12, 14, 7, 9, 4, 6, 15, 13, 0],
];
const _lastRoundOrder = [
  [8, 13, 6, 7, 0, 5, 10, 3, 12, 9, 2, 11, 4, 1, 14, 15],
  [4, 9, 2, 11, 12, 1, 6, 7, 8, 5, 14, 3, 0, 13, 10, 15],
  [12, 5, 2, 15, 8, 1, 14, 3, 4, 13, 10, 7, 0, 9, 6, 11],
  [8, 5, 2, 3, 12, 1, 10, 11, 4, 9, 14, 7, 0, 13, 6, 15],
];

/// Substitution tables for the pinned native SDK. No native code is executed.
final class V5CipherTables {
  V5CipherTables._(this._boxes);
  final List<Uint8List> _boxes;

  static Future<V5CipherTables> read(VerifiedApkMaterials materials) async =>
      V5CipherTables.fromNative(
        await materials.read(ApkMaterial.nativeLibrary),
      );

  factory V5CipherTables.fromNative(List<int> nativeBytes) {
    final pin =
        OfficialApkProfile.hongguo74332.entries[ApkMaterial.nativeLibrary]!;
    if (nativeBytes.length != pin.size ||
        sha256.convert(nativeBytes).toString() != pin.sha256) {
      throw const FormatException('Unsupported v5 cipher material');
    }
    const offset = 0xffcf9;
    return V5CipherTables.fromSubstitutionTables([
      for (var table = 0; table < 4; table++)
        nativeBytes.sublist(offset + table * 256, offset + (table + 1) * 256),
    ]);
  }

  /// Explicit table injection for tests or a separately verified provider.
  /// Shape validation here does not substitute for APK material verification.
  factory V5CipherTables.fromSubstitutionTables(List<List<int>> tables) {
    if (tables.length != 4) throw ArgumentError('Four cipher tables required');
    final boxes = <Uint8List>[];
    for (final table in tables) {
      _validateOctets(table, length: 256);
      if (table.toSet().length != 256) {
        throw ArgumentError('Cipher table must be a permutation');
      }
      boxes.add(Uint8List.fromList(table).asUnmodifiableView());
    }
    return V5CipherTables._(List.unmodifiable(boxes));
  }
}

/// The two-block, two-round variant used by the v5 envelope's bit plane.
/// This is not standard AES and does not implement request field 13.
final class V5MedusaCipher {
  V5MedusaCipher._(
    this._box,
    this._iv,
    this._roundKeys,
    this._lastKey,
    this._selector,
  );

  factory V5MedusaCipher({
    required List<int> key,
    required List<int> iv,
    required int khronos,
    required V5CipherTables tables,
  }) {
    _validateOctets(key, length: 16);
    _validateOctets(iv, length: 16);
    _uint32(khronos);
    final selector = khronos & 3;
    final box = tables._boxes[selector];
    final expanded = _expandKey(key, _initialWords[selector], box);
    final columns = _keyColumns[selector];
    final roundKeys = <Uint8List>[
      for (var round = 0; round < 3; round++)
        Uint8List.fromList([
          for (var row = 0; row < 4; row++)
            for (var column = 0; column < 4; column++)
              expanded[round * 16 + row * 4 + columns[column]],
        ]),
    ];
    return V5MedusaCipher._(
      box,
      Uint8List.fromList(iv),
      roundKeys,
      Uint8List.fromList(expanded.sublist(16, 32)),
      selector,
    );
  }

  factory V5MedusaCipher.fromSigningKey({
    required List<int> signingKey,
    required int khronos,
    required V5CipherTables tables,
  }) {
    _validateOctets(signingKey, length: 32);
    return V5MedusaCipher(
      key: md5.convert(signingKey.sublist(0, 16)).bytes,
      iv: md5.convert(signingKey.sublist(16, 32)).bytes,
      khronos: khronos,
      tables: tables,
    );
  }

  final Uint8List _box, _iv, _lastKey;
  final List<Uint8List> _roundKeys;
  final int _selector;

  /// Encrypts exactly 32 bytes with chaining between the two blocks.
  Uint8List encryptPlane(List<int> plane) {
    _validateOctets(plane, length: 32);
    final result = Uint8List(32);
    var previous = _iv;
    for (var at = 0; at < 32; at += 16) {
      var state = Uint8List.fromList([
        for (var i = 0; i < 16; i++)
          plane[at + i] ^ previous[i] ^ _roundKeys[0][i],
      ]);
      state = _substitute(state);
      state = _permute(state, _firstRoundOrder[_selector]);
      state = _mixColumns(state);
      for (var i = 0; i < 16; i++) {
        state[i] ^= _roundKeys[1][i];
      }
      state = _substitute(state);
      state = _permute(state, _lastRoundOrder[_selector]);
      for (var i = 0; i < 16; i++) {
        state[i] ^= _roundKeys[2][i] ^ _lastKey[i];
      }
      result.setRange(at, at + 16, state);
      previous = state;
    }
    return result;
  }

  /// Replaces one bit in each of the first 248 packet bytes and prefixes the
  /// final cipher byte. Bytes after this region are preserved exactly.
  Uint8List scatterPacket(List<int> packet) {
    _validateOctets(packet);
    if (packet.length < 248 || packet.length > 65536) {
      throw ArgumentError('Invalid v5 packet size');
    }
    final plane = Uint8List(32);
    for (var i = 0; i < 31; i++) {
      for (var j = 0; j < 8; j++) {
        plane[i] |=
            ((packet[i * 8 + j] >> _sourceBits[j]) & 1) << _planeBits[j];
      }
    }
    plane[31] = 1;
    final encrypted = encryptPlane(plane);
    final result = Uint8List(packet.length + 1)
      ..[0] = encrypted[31]
      ..setRange(1, packet.length + 1, packet);
    for (var i = 0; i < 31; i++) {
      for (var j = 0; j < 8; j++) {
        final at = i * 8 + j + 1;
        final mask = 1 << _sourceBits[j];
        result[at] =
            (result[at] & ~mask) |
            (((encrypted[i] >> _planeBits[j]) & 1) << _sourceBits[j]);
      }
    }
    return result;
  }

  Uint8List _substitute(List<int> state) =>
      Uint8List.fromList([for (final value in state) _box[value]]);
}

/// Completes the envelope around an already-computed v5 protobuf message.
/// Callers own field 13, environment/session values, and final request binding.
/// Both nonces are explicit so production can use its own fresh random source.
String buildV5MedusaEnvelope({
  required List<int> encodedMessage,
  required List<int> signingKey,
  required int khronos,
  required int nonce,
  required int packetNonce,
  required V5CipherTables tables,
}) {
  _uint32(khronos);
  _uint32(nonce);
  _uint32(packetNonce);
  _validateOctets(signingKey, length: 32);
  _validateOctets(encodedMessage);
  // Keep the nonce and mode trailer outside the scattered region; the upper
  // bound is this implementation's memory budget, not a server size claim.
  if (encodedMessage.length < 239 || encodedMessage.length > 65500) {
    throw ArgumentError('Invalid encoded Medusa message size');
  }
  final message = WireMessage.decode(encodedMessage);
  final magic = message.required(1, 2).bytes;
  final mode = message.required(10, 2).bytes;
  final field13 = message.required(13, 2).bytes;
  final queryPrefix = message.required(14, 2).bytes;
  if (_signed(message.required(2, 0).integer) != BigInt.from(5) ||
      _signed(message.required(12, 0).integer) != BigInt.from(khronos) ||
      magic.length != 16 ||
      mode.length != 8 ||
      mode.skip(2).any((v) => v != 0) ||
      field13.length != 20 ||
      queryPrefix.length != 6) {
    throw const FormatException('Inconsistent v5 message fields');
  }
  final key = deriveV5MedusaMessageKey(signingKey: signingKey, nonce: nonce);
  final transformed = transformV5MedusaMessage(
    message: encodedMessage,
    derivedKey: key,
  );
  final mixed = mixV5MedusaOuter(
    transformedMessage: transformed,
    mode: mode.sublist(0, 2),
    nonce: nonce,
  );
  final check =
      0x18000001 | ((queryPrefix[0] & 63) << 14) | ((field13[0] & 63) << 8);
  final packet = Uint8List(11 + mixed.length);
  final bytes = ByteData.sublistView(packet);
  packet[0] = 0xca;
  bytes.setUint32(1, packetNonce, Endian.little);
  bytes.setUint32(5, check, Endian.little);
  packet.setRange(9, 9 + mixed.length, mixed);
  bytes.setUint16(packet.length - 2, nonce >> 16, Endian.little);
  final encrypted = V5MedusaCipher.fromSigningKey(
    signingKey: signingKey,
    khronos: khronos,
    tables: tables,
  ).scatterPacket(packet);
  return V5MedusaFrame(
    khronos: khronos,
    nonce: nonce,
    magic: magic,
    scatteredPacket: encrypted.sublist(0, encrypted.length - 2),
  ).encode();
}

Uint8List _expandKey(List<int> key, int initial, List<int> box) {
  final expanded = Uint8List(48);
  for (var i = 0; i < 16; i++) {
    expanded[i] = key[i] ^ ((initial >> ((i & 3) * 8)) & 255);
  }
  var rounds = 8;
  for (var i = 4; i < 12; i++) {
    final at = 4 * (i - 1);
    var a = expanded[at], b = expanded[at + 1];
    var c = expanded[at + 2], d = expanded[at + 3];
    if ((i & 3) == 0) {
      final first = ((initial >> (rounds & 24)) ^ box[b]) & 255;
      b = box[c];
      c = box[d];
      d = box[a];
      a = first;
    }
    rounds += 2;
    expanded[at + 4] = a ^ expanded[at - 12];
    expanded[at + 5] = b ^ expanded[at - 11];
    expanded[at + 6] = c ^ expanded[at - 10];
    expanded[at + 7] = d ^ expanded[at - 9];
  }
  return expanded;
}

Uint8List _permute(List<int> values, List<int> order) =>
    Uint8List.fromList([for (final i in order) values[i]]);

Uint8List _mixColumns(List<int> data) {
  final out = Uint8List(16);
  int xtime(int x) => ((x << 1) ^ ((x & 128) != 0 ? 0x1b : 0)) & 255;
  for (var col = 0; col < 4; col++) {
    final a = data[col], b = data[4 + col];
    final c = data[8 + col], d = data[12 + col];
    final combined = a ^ b ^ c ^ d;
    out[col] = a ^ combined ^ xtime(a ^ b);
    out[4 + col] = b ^ combined ^ xtime(b ^ c);
    out[8 + col] = c ^ combined ^ xtime(c ^ d);
    out[12 + col] = d ^ combined ^ xtime(d ^ a);
  }
  return out;
}

BigInt _signed(BigInt value) => (value >> 1) ^ -(value & BigInt.one);
void _uint32(int value) {
  if (value < 0 || value > 0xffffffff) throw ArgumentError('Expected uint32');
}

void _validateOctets(List<int> value, {int? length}) {
  if ((length != null && value.length != length) ||
      value.any((v) => v < 0 || v > 255)) {
    throw ArgumentError('Invalid octet sequence');
  }
}
