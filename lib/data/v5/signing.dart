// SPDX-License-Identifier: GPL-3.0-only
// Gorgon/Helios primitives derive from this project's GPL signer.cjs. Their v5
// input contract was independently checked against official 7.4.3.32 traffic.
// This file does not implement the Medusa envelope or the SDK session lifecycle.
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/digests/sm3.dart';

/// Immutable bytes used by every signature for one already encoded request.
///
/// [body] must contain the bytes sent on the wire, including compression. Null
/// means no entity; an empty entity is a distinct input and has an MD5 digest.
/// The raw query is taken from [url] without decoding, sorting or re-encoding.
final class V5RequestInput {
  V5RequestInput({required this.url, required this.khronos, List<int>? body})
    : _body = body == null ? null : Uint8List.fromList(body) {
    _uint(khronos, 32, 'khronos');
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.hasFragment ||
        uri.userInfo.isNotEmpty ||
        url.codeUnits.any((v) => v <= 0x20 || v > 0x7e)) {
      throw ArgumentError('Signing requires a final encoded HTTPS URL');
    }
    if (RegExp(r'%(?![0-9a-fA-F]{2})').hasMatch(url)) {
      throw ArgumentError('Malformed percent encoding');
    }
  }

  final String url;
  final int khronos;
  final Uint8List? _body;

  bool get hasBody => _body != null;
  Uint8List? get body => _body?.asUnmodifiableView();
  String get query {
    final start = url.indexOf('?');
    return start < 0 ? '' : url.substring(start + 1);
  }

  Uint8List get queryBytes => Uint8List.fromList(ascii.encode(query));
  Uint8List get queryMd5 => Uint8List.fromList(md5.convert(queryBytes).bytes);
  Uint8List get querySm3 => SM3Digest().process(queryBytes);
  Uint8List get bodyMd5 => _body == null
      ? Uint8List(16)
      : Uint8List.fromList(md5.convert(_body).bytes);
  String? get bodyStub =>
      _body == null ? null : md5.convert(_body).toString().toUpperCase();
  String get argus => base64Encode(_le32(khronos));
}

/// The two Gorgon mode bytes come from SDK state. They must not be inferred from
/// the URL or silently replaced with the legacy 0x40, 0x01 pair.
final class V5GorgonMode {
  V5GorgonMode(this.first, this.second) {
    _uint(first, 8, 'first mode byte');
    _uint(second, 8, 'second mode byte');
  }
  final int first, second;
}

/// Produces the 26-byte, hex encoded 0x8404 Gorgon family.
///
/// [nonce] is a fresh uint16. Official 7.4.3.32 uses [sdkVersion] 0x040a0300.
/// Inputs are explicit so a session can supply its actual version and mode.
String v5Gorgon({
  required V5RequestInput request,
  required V5GorgonMode mode,
  required int nonce,
  required int sdkVersion,
}) {
  _uint(nonce, 16, 'nonce');
  _uint(sdkVersion, 32, 'sdkVersion');
  final payload = Uint8List(20)
    ..setRange(0, 4, request.queryMd5)
    ..setRange(4, 8, request.bodyMd5)
    ..setRange(12, 16, _le32(sdkVersion));
  ByteData.sublistView(payload).setUint32(16, request.khronos, Endian.big);
  final key = [
    0x4a,
    mode.first,
    0x16,
    nonce >> 8,
    0x47,
    0x6c,
    mode.second,
    nonce & 0xff,
  ];
  final state = Uint8List.fromList(List.generate(256, (i) => i));
  var j = 0;
  // This is the official overwrite variant, not standard RC4's swap.
  for (var i = 0; i < 256; i++) {
    j = (j + state[i] + key[i & 7]) & 0xff;
    state[i] = state[j];
  }
  j = 0;
  for (var i = 0; i < payload.length; i++) {
    j += state[i + 1];
    final value = state[j & 0xff];
    state[i + 1] = value;
    payload[i] ^= state[(value * 2) & 0xff];
  }
  for (var i = 0; i < payload.length; i++) {
    final swapped = ((payload[i] >> 4) | (payload[i] << 4)) & 0xff;
    final next = payload[(i + 1) % payload.length];
    payload[i] = (~(_reverseByte(next ^ swapped) ^ 20)) & 0xff;
  }
  return _hex([
    0x84,
    0x04,
    nonce & 0xff,
    nonce >> 8,
    mode.first,
    mode.second,
    ...payload,
  ]);
}

/// Helios's 4-byte nonce and independently encrypted, padded 16-byte blocks.
///
/// App and license IDs must come from the installation's validated SDK profile.
/// No captured device identity, token, signature or nonce is stored here.
String v5Helios({
  required int khronos,
  required String appId,
  required String licenseId,
  required int nonce,
}) {
  _uint(khronos, 32, 'khronos');
  _uint(nonce, 32, 'nonce');
  final decimal = RegExp(r'^[0-9]{1,20}$');
  if (!decimal.hasMatch(appId) || !decimal.hasMatch(licenseId)) {
    throw ArgumentError('App and license IDs must be decimal strings');
  }
  final random = _le32(nonce);
  final keyAscii = ascii.encode(
    md5.convert([...random, ...ascii.encode(appId)]).toString(),
  );
  final words = List.generate(4, (i) => _read64(keyAscii, i * 8));
  final roundKeys = <BigInt>[words[0]];
  var a = words[0], b = words[1];
  final queue = [words[2], words[3]];
  for (var i = 0; i < 34; i++) {
    final next = ((_ror64(b, 8) + a) & _mask64) ^ BigInt.from(i);
    queue.add(next);
    a = next ^ _ror64(a, 61);
    roundKeys.add(a);
    b = queue.removeAt(0);
  }
  final plaintext = ascii.encode('$khronos-$licenseId-$appId');
  final padding = 16 - plaintext.length % 16;
  final padded = [...plaintext, ...List.filled(padding, padding)];
  final output = BytesBuilder(copy: false)..add(random);
  for (var at = 0; at < padded.length; at += 16) {
    var left = _read64(padded, at), right = _read64(padded, at + 8);
    for (var round = 0; round < 34; round++) {
      right = roundKeys[round] ^ ((left + _ror64(right, 8)) & _mask64);
      left = right ^ _ror64(left, 61);
    }
    output
      ..add(_le64(left))
      ..add(_le64(right));
  }
  return base64Encode(output.toBytes());
}

final _mask64 = (BigInt.one << 64) - BigInt.one;
BigInt _ror64(BigInt n, int bits) =>
    ((n >> bits) | (n << (64 - bits))) & _mask64;
BigInt _read64(List<int> data, int offset) {
  var result = BigInt.zero;
  for (var i = 7; i >= 0; i--) {
    result = (result << 8) | BigInt.from(data[offset + i]);
  }
  return result;
}

Uint8List _le64(BigInt value) => Uint8List.fromList(
  List.generate(8, (i) => ((value >> (i * 8)) & BigInt.from(255)).toInt()),
);
Uint8List _le32(int value) =>
    Uint8List(4)..buffer.asByteData().setUint32(0, value, Endian.little);
int _reverseByte(int value) {
  var result = 0;
  for (var bit = 0; bit < 8; bit++) {
    result = (result << 1) | ((value >> bit) & 1);
  }
  return result;
}

String _hex(List<int> bytes) =>
    bytes.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
void _uint(int value, int bits, String name) {
  if (value < 0 || value >= (1 << bits)) {
    throw ArgumentError('$name must be uint$bits');
  }
}
