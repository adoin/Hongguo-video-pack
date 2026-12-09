// SPDX-License-Identifier: GPL-3.0-only
// Schema independently recovered from official SDK 7.4.3.32 protobuf-c
// descriptor 0x3d9d38 and verified against its native packer with synthetic data.
// Outer framing was checked against 416 authorized official observations.
// The bit-plane cipher is in envelope_cipher.dart; field 13 is caller supplied.
import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/digests/sm3.dart';

import 'wire.dart';

const _sint32Fields = {2, 3, 9, 17, 21, 22, 26, 28};
const _stringFields = {4, 5, 6, 7, 8, 16, 20, 24};
const _byteFields = {1, 10, 13, 14, 18, 19, 27};
const _messageFields = {15, 23, 25};

/// Encodes only caller-supplied values using the official 29-field schema.
///
/// This supplies no session, device, runtime or field-13 values. Integers may be
/// int or BigInt; byte and nested-message fields are lists of octets. Empty
/// nested messages remain present, while scalar defaults are omitted, matching
/// protobuf-c's PROTOBUF_C_LABEL_NONE behavior for this descriptor.
Uint8List encodeV5MedusaMessage(Map<int, Object> fields) {
  final writer = WireWriter();
  final ordered = fields.keys.toList()..sort();
  for (final field in ordered) {
    final value = fields[field]!;
    if (_sint32Fields.contains(field) || field == 12) {
      final n = _integer(value);
      final bits = field == 12 ? 64 : 32;
      final bound = BigInt.one << (bits - 1);
      if (n < -bound || n >= bound) {
        throw ArgumentError('Field $field must be sint$bits');
      }
      if (n != BigInt.zero) writer.signed(field, n);
    } else if (field == 11) {
      final n = _integer(value);
      final bound = BigInt.one << 31;
      if (n < -bound || n >= bound) {
        throw ArgumentError('Field 11 must be an int32 enum');
      }
      if (n != BigInt.zero) {
        writer.uint(field, n.isNegative ? (BigInt.one << 64) + n : n);
      }
    } else if (field == 29) {
      final n = _integer(value);
      if (n.isNegative || n >= BigInt.one << 32) {
        throw ArgumentError('Field 29 must be uint32');
      }
      if (n != BigInt.zero) writer.uint(field, n);
    } else if (_stringFields.contains(field)) {
      if (value is! String) {
        throw ArgumentError('Field $field must be a string');
      }
      if (value.isNotEmpty) writer.string(field, value);
    } else if (_byteFields.contains(field) || _messageFields.contains(field)) {
      if (value is! List<int> || value.any((v) => v < 0 || v > 255)) {
        throw ArgumentError('Field $field must contain octets');
      }
      if (_messageFields.contains(field)) {
        WireMessage.decode(value);
        writer.bytes(field, value);
      } else if (value.isNotEmpty) {
        writer.bytes(field, value);
      }
    } else {
      throw ArgumentError('Unknown Medusa field');
    }
  }
  return writer.finish();
}

/// The outer version/hash words, nonce and already-scattered packet.
///
/// Constructing a frame does not encrypt or sign a request. [scatteredPacket]
/// starts with the cipher's extra byte and excludes the final two nonce bytes.
final class V5MedusaFrame {
  V5MedusaFrame({
    required this.khronos,
    required this.nonce,
    required List<int> magic,
    required List<int> scatteredPacket,
  }) : _magic = Uint8List.fromList(magic),
       _packet = Uint8List.fromList(scatteredPacket) {
    _uint32(khronos);
    _uint32(nonce);
    if (magic.length != 16 || magic.any((v) => v < 0 || v > 255)) {
      throw ArgumentError('Medusa magic must contain 16 octets');
    }
    if (scatteredPacket.length < 257 ||
        scatteredPacket.length > 65536 ||
        scatteredPacket.any((v) => v < 0 || v > 255)) {
      throw ArgumentError('Invalid scattered packet length or octets');
    }
  }

  factory V5MedusaFrame.decode(String encoded, {required int khronos}) {
    _uint32(khronos);
    if (encoded.length > 90000) throw const FormatException('Frame limit');
    final bytes = base64Decode(encoded);
    if (bytes.length < 283 || bytes.length > 65562) {
      throw const FormatException('Invalid frame length');
    }
    final data = ByteData.sublistView(bytes);
    if ((data.getUint32(0, Endian.little) ^ khronos) != 5 ||
        bytes[22] != 0 ||
        bytes[23] != 1) {
      throw const FormatException('Unsupported Medusa frame');
    }
    final magic = Uint8List(16);
    final output = ByteData.sublistView(magic);
    for (var i = 0; i < 16; i += 4) {
      output.setUint32(
        i,
        data.getUint32(i + 4, Endian.little) ^ khronos,
        Endian.little,
      );
    }
    final nonce =
        data.getUint16(20, Endian.little) |
        (data.getUint16(bytes.length - 2, Endian.little) << 16);
    return V5MedusaFrame(
      khronos: khronos,
      nonce: nonce,
      magic: magic,
      scatteredPacket: bytes.sublist(24, bytes.length - 2),
    );
  }

  final int khronos, nonce;
  final Uint8List _magic, _packet;
  Uint8List get magic => _magic.asUnmodifiableView();
  Uint8List get scatteredPacket => _packet.asUnmodifiableView();

  String encode() {
    final bytes = Uint8List(26 + _packet.length);
    final data = ByteData.sublistView(bytes);
    data.setUint32(0, 5 ^ khronos, Endian.little);
    final magicData = ByteData.sublistView(_magic);
    for (var i = 0; i < 16; i += 4) {
      data.setUint32(
        i + 4,
        magicData.getUint32(i, Endian.little) ^ khronos,
        Endian.little,
      );
    }
    data.setUint16(20, nonce & 0xffff, Endian.little);
    bytes[23] = 1;
    bytes.setRange(24, 24 + _packet.length, _packet);
    data.setUint16(bytes.length - 2, nonce >> 16, Endian.little);
    return base64Encode(bytes);
  }

  /// The mode trailer is beyond the 248 scattered bytes for accepted frames.
  /// It is the same two mode bytes carried by the associated Gorgon header.
  Uint8List readMode() {
    final seed = _outerSeed(nonce);
    final result = Uint8List(8);
    for (var i = 0; i < 8; i++) {
      final at = _packet.length - 1 - i;
      result[i] = _packet[at] ^ seed[(~(at - 10)) & 3];
    }
    if (result.skip(2).any((v) => v != 0)) {
      throw const FormatException('Invalid Medusa mode trailer');
    }
    return Uint8List.sublistView(result, 0, 2).asUnmodifiableView();
  }
}

/// Mixes an already-transformed message with the mode trailer and nonce seed.
/// The resulting bytes precede the bit-plane cipher in envelope_cipher.dart.
Uint8List mixV5MedusaOuter({
  required List<int> transformedMessage,
  required List<int> mode,
  required int nonce,
}) {
  _uint32(nonce);
  if (mode.length != 2 ||
      [...mode, ...transformedMessage].any((v) => v < 0 || v > 255)) {
    throw ArgumentError('Invalid mode or message octets');
  }
  final input = [...mode, ...List.filled(6, 0), ...transformedMessage];
  final seed = _outerSeed(nonce);
  return Uint8List.fromList(
    List.generate(
      input.length,
      (i) => input[input.length - 1 - i] ^ seed[(~i) & 3],
    ),
  );
}

/// Derives the message transform key from the validated license's `sign_key`.
///
/// The license value is decoded by its owner and must contain exactly 32 bytes.
/// This derivation and the transform below are inherited from the project's GPL
/// signer, with their v5 use independently checked using official observations.
Uint8List deriveV5MedusaMessageKey({
  required List<int> signingKey,
  required int nonce,
}) {
  _uint32(nonce);
  _octets(signingKey, length: 32);
  final random = Uint8List(4)
    ..buffer.asByteData().setUint32(0, nonce, Endian.little);
  return SM3Digest().process(
    Uint8List.fromList([...signingKey, ...random, ...signingKey]),
  );
}

/// Performs the byte transform before outer mixing and the v5 block cipher.
/// This does not scatter bits or compute field 13.
Uint8List transformV5MedusaMessage({
  required List<int> message,
  required List<int> derivedKey,
}) {
  _octets(derivedKey, length: 32);
  _octets(message);
  if (message.length < 4 || message.length > 65536) {
    throw ArgumentError('Message transform requires 4 to 65536 octets');
  }
  final out = Uint8List(message.length);
  for (var i = 0; i < message.length; i++) {
    final at = (i * 4) & 28;
    final first = derivedKey[at], second = derivedKey[at + 1];
    var value = _rotateByte(message[i], 4);
    value = (~(value + first)) ^ second;
    value = _rotateByte(value & 255, 3);
    value = ((value + second) & 255) ^ first;
    out[out.length - 1 - i] = (~value) & 255;
  }
  final lastPair = out[out.length - 1] ^ out[out.length - 2];
  final first = out[0];
  out[0] = (~lastPair + first) & 255;
  out[1] = ((out[0] ^ out[out.length - 1] ^ 254) + out[1]) & 255;
  out[2] = (out[2] + ((lastPair - first) ^ _rotateByte(out[1], 3) ^ 2)) & 255;
  for (var i = 0; i < out.length - 4; i++) {
    final combined = _rotateByte(out[i + 2], 3) ^ out[i + 1] ^ (i + 3);
    out[i + 3] = (~combined + out[i + 3]) & 255;
  }
  out[out.length - 1] ^= out[out.length - 2];
  var sum = 0;
  for (var i = 1; i < out.length; i++) {
    sum += out[i];
  }
  out[0] = ((out[0] ^ out[1]) + sum) & 255;
  return out;
}

int _rotateByte(int value, int bits) =>
    ((value << bits) | (value >> (8 - bits))) & 255;
void _octets(List<int> value, {int? length}) {
  if ((length != null && value.length != length) ||
      value.any((v) => v < 0 || v > 255)) {
    throw ArgumentError('Invalid octet sequence');
  }
}

Uint8List _outerSeed(int nonce) {
  final middle = (nonce >> 16) & 255;
  final word = ~(((middle << 11) | (nonce >> 24)) ^ (middle >> 5) ^ middle);
  return Uint8List(4)
    ..buffer.asByteData().setUint32(0, word & 0xffffffff, Endian.little);
}

BigInt _integer(Object value) {
  if (value is BigInt) return value;
  if (value is int) return BigInt.from(value);
  throw ArgumentError('Expected an integer');
}

void _uint32(int value) {
  if (value < 0 || value > 0xffffffff) throw ArgumentError('Expected uint32');
}
