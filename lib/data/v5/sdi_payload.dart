// SPDX-License-Identifier: GPL-3.0-only
// Independently reconstructed from official SDI VM execution and synthetic
// encode/decode comparisons. License material and installation state are inputs.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart' as pc;

import 'sdi_envelope.dart';
import 'sdi_token_response.dart';

/// Confirmed normal-client type-2 payload with inner frame variant 3.
///
/// The caller supplies common_key from verified, application-bound SDK material.
/// Other payload kinds and frame variants fail rather than selecting a fallback.
class SdiType2Codec {
  SdiType2Codec({required List<int> commonKey, Random? randomness})
    : _commonKey = _validatedBytes(commonKey, exact: 32),
      _random = randomness ?? Random.secure();

  static const payloadKind = 2;
  static const frameVariant = 3;
  static const maximumPlaintextBytes = 65536;
  static const maximumPayloadBytes = 65000;
  static const _mask = 0xffffffff;
  static const _delta = 0x9e3779b9;

  // Official normal-client frame parameters, independently recovered from
  // 0x290064 and verified as inputs to the SDI VM. These are protocol constants,
  // not the application-bound common_key or a captured installation ticket.
  static const _frameKey = [0x782399bd, 0xfacedead, 0x32303130, 0x30343034];
  static const _ivTail = [0x27, 0x04, 0x20, 0x20];
  final Uint8List _commonKey;
  final Random _random;

  /// [nonce] is a fresh caller-owned four-byte value, carried in the frame.
  Uint8List encode(List<int> plaintext, {required List<int> nonce}) {
    final source = _validatedBytes(plaintext, maximum: maximumPlaintextBytes);
    final salt = _validatedBytes(nonce, exact: 4);
    if (source.isEmpty) throw ArgumentError('Empty SDI plaintext');
    final compressed = ZLibCodec(level: 0).encode(source);
    final packed = Uint8List(4 + compressed.length);
    ByteData.sublistView(packed).setUint32(0, source.length, Endian.little);
    packed.setRange(4, packed.length, compressed);

    final padding = (-packed.length) & 7;
    final start = padding & 3 == 0 ? 4 : padding & 3;
    final blockLength = packed.length + padding + 8;
    if (blockLength + 5 + 16 > maximumPayloadBytes) {
      throw const SdiPayloadFailure('payload_size');
    }
    final blocks = Uint8List.fromList([
      for (var i = 0; i < blockLength; i++) _random.nextInt(256),
    ]);
    blocks[0] = (blocks[0] & 0xf8) | padding;
    blocks.setRange(start, start + packed.length, packed);
    final encrypted = _frameCbc(blocks, salt, encrypt: true);
    final frame = Uint8List(encrypted.length + 5)
      ..[0] = encrypted[0] ^ frameVariant
      ..setRange(1, encrypted.length + 1, encrypted)
      ..setRange(encrypted.length + 1, encrypted.length + 5, salt);
    return _aesEncrypt(frame);
  }

  Uint8List encodeRequest(
    List<int> plaintext, {
    required List<int> nonce,
    required DateTime createdAt,
  }) => SdiRequestEnvelope(
    encryptedPayload: encode(plaintext, nonce: nonce),
    payloadKind: payloadKind,
    createdAt: createdAt,
  ).encode();

  Uint8List decode(List<int> ciphertext, {required int payloadKind}) {
    if (payloadKind != SdiType2Codec.payloadKind) {
      throw const SdiPayloadFailure('unsupported_payload_kind');
    }
    try {
      final input = _validatedBytes(ciphertext, maximum: maximumPayloadBytes);
      if (input.isEmpty || input.length % 16 != 0) {
        throw const SdiPayloadFailure('ciphertext_size');
      }
      final frame = _aesDecrypt(input);
      if (frame.length < 13 || frame.length % 8 != 5) {
        throw const SdiPayloadFailure('frame_size');
      }
      if (frame[0] ^ frame[1] != frameVariant) {
        throw const SdiPayloadFailure('unsupported_frame_variant');
      }
      final nonce = Uint8List.sublistView(frame, frame.length - 4);
      final blocks = _frameCbc(
        Uint8List.sublistView(frame, 1, frame.length - 4),
        nonce,
        encrypt: false,
      );
      final padding = blocks[0] & 7;
      final start = padding & 3 == 0 ? 4 : padding & 3;
      final size = blocks.length - 8 - padding;
      if (size < 4 || start + size > blocks.length) {
        throw const SdiPayloadFailure('frame_padding');
      }
      final packed = Uint8List.sublistView(blocks, start, start + size);
      final declared = ByteData.sublistView(packed).getUint32(0, Endian.little);
      if (declared > maximumPlaintextBytes) {
        throw const SdiPayloadFailure('plaintext_size');
      }
      final sink = _BoundedPlaintext(declared);
      final inflater = ZLibDecoder().startChunkedConversion(sink);
      inflater.add(Uint8List.sublistView(packed, 4));
      inflater.close();
      final result = sink.bytes.takeBytes();
      if (result.length != declared) {
        throw const SdiPayloadFailure('plaintext_length');
      }
      return result;
    } on SdiPayloadFailure {
      rethrow;
    } on Object {
      // Inflater and crypto failures must not expose their input or key.
      throw const SdiPayloadFailure('malformed_payload');
    }
  }

  /// HTTP success alone is insufficient: this also requires an accepted inner
  /// business code and a nonempty ticket. It does not infer a ticket lifetime.
  SdiTokenResponse decodeResponse({
    required int httpStatus,
    required List<int> body,
  }) {
    final envelope = SdiResponseEnvelope.decode(
      httpStatus: httpStatus,
      body: body,
    );
    final response = SdiTokenResponse.decodePlaintext(
      decode(envelope.encryptedPayload, payloadKind: envelope.payloadKind),
    );
    response.requireAccepted();
    return response;
  }

  Uint8List _frameCbc(
    Uint8List input,
    Uint8List nonce, {
    required bool encrypt,
  }) {
    final rounds =
        32 + 8 * (ByteData.sublistView(nonce).getUint32(0, Endian.little) % 5);
    var previous = Uint8List.fromList([...nonce, ..._ivTail]);
    final output = Uint8List(input.length);
    for (var at = 0; at < input.length; at += 8) {
      final block = Uint8List.sublistView(input, at, at + 8);
      if (encrypt) {
        final mixed = Uint8List.fromList([
          for (var i = 0; i < 8; i++) block[i] ^ previous[i],
        ]);
        previous = _xtea(mixed, rounds, encrypt: true);
        output.setRange(at, at + 8, previous);
      } else {
        final decrypted = _xtea(block, rounds, encrypt: false);
        for (var i = 0; i < 8; i++) {
          output[at + i] = decrypted[i] ^ previous[i];
        }
        previous = block;
      }
    }
    return output;
  }

  Uint8List _xtea(Uint8List block, int rounds, {required bool encrypt}) {
    final data = ByteData.sublistView(block);
    var left = data.getUint32(0, Endian.big);
    var right = data.getUint32(4, Endian.big);
    var sum = encrypt ? 0 : (_delta * rounds) & _mask;
    for (var round = 0; round < rounds; round++) {
      if (encrypt) {
        left = (left + _mix(right, sum, _frameKey[sum & 3])) & _mask;
        sum = (sum + _delta) & _mask;
        right = (right + _mix(left, sum, _frameKey[(sum >> 11) & 3])) & _mask;
      } else {
        right = (right - _mix(left, sum, _frameKey[(sum >> 11) & 3])) & _mask;
        sum = (sum - _delta) & _mask;
        left = (left - _mix(right, sum, _frameKey[sum & 3])) & _mask;
      }
    }
    final output = Uint8List(8);
    ByteData.sublistView(output)
      ..setUint32(0, left, Endian.big)
      ..setUint32(4, right, Endian.big);
    return output;
  }

  static int _mix(int value, int sum, int key) =>
      (((value << 4) ^ (value >> 5)) + value) ^ (sum + key);

  pc.CBCBlockCipher _aes(bool encrypt) =>
      pc.CBCBlockCipher(pc.AESEngine())..init(
        encrypt,
        pc.ParametersWithIV<pc.KeyParameter>(
          pc.KeyParameter(_commonKey.sublist(0, 16)),
          _commonKey.sublist(16),
        ),
      );

  Uint8List _aesEncrypt(Uint8List frame) {
    final padding = 16 - frame.length % 16;
    final input = Uint8List.fromList([
      ...frame,
      ...List<int>.filled(padding, padding),
    ]);
    final output = Uint8List(input.length);
    final aes = _aes(true);
    for (var at = 0; at < input.length; at += 16) {
      aes.processBlock(input, at, output, at);
    }
    return output;
  }

  Uint8List _aesDecrypt(Uint8List ciphertext) {
    final output = Uint8List(ciphertext.length);
    final aes = _aes(false);
    for (var at = 0; at < ciphertext.length; at += 16) {
      aes.processBlock(ciphertext, at, output, at);
    }
    final padding = output.last;
    if (padding < 1 ||
        padding > 16 ||
        output
            .sublist(output.length - padding)
            .any((byte) => byte != padding)) {
      throw const SdiPayloadFailure('aes_padding');
    }
    return Uint8List.sublistView(output, 0, output.length - padding);
  }

  @override
  String toString() => 'SdiType2Codec([material redacted])';
}

class SdiPayloadFailure implements Exception {
  const SdiPayloadFailure(this.stage);
  final String stage;
  @override
  String toString() => 'SdiPayloadFailure($stage)';
}

Uint8List _validatedBytes(List<int> value, {int? exact, int? maximum}) {
  if ((exact != null && value.length != exact) ||
      (maximum != null && value.length > maximum) ||
      value.any((byte) => byte < 0 || byte > 255)) {
    throw ArgumentError('Invalid SDI byte input');
  }
  return Uint8List.fromList(value);
}

class _BoundedPlaintext implements Sink<List<int>> {
  _BoundedPlaintext(this.limit);
  final int limit;
  final bytes = BytesBuilder(copy: false);
  @override
  void add(List<int> chunk) {
    if (chunk.length > limit - bytes.length) {
      throw const SdiPayloadFailure('plaintext_size');
    }
    bytes.add(chunk);
  }

  @override
  void close() {}
}
