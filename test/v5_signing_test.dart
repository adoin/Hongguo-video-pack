// SPDX-License-Identifier: GPL-3.0-only
// Synthetic vectors cross-checked with the project's pre-existing GPL JS
// primitives. No captured request, identity, nonce or signature is a fixture.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/signing.dart';

void main() {
  const query = 'aid=8662&name=%E6%B5%8B%E8%AF%95&value=%2f%2F+%20';
  V5RequestInput request({List<int>? body}) => V5RequestInput(
    url: 'https://example.com/endpoint?$query',
    khronos: 1700000000,
    body: body,
  );

  test('Gorgon binds raw query, body, timestamp, SDK and mode', () {
    final input = request(body: utf8.encode('{"example":true}'));
    String sign(V5RequestInput data, int mode) => v5Gorgon(
      request: data,
      mode: V5GorgonMode(0x40, mode),
      nonce: 0xabcd,
      sdkVersion: 0x040a0300,
    );
    expect(input.query, query);
    expect(
      sign(input, 0x81),
      '8404cdab4081a7feb10cab0ad63e988d8f63a06b027b08042772',
    );
    expect(sign(input, 0x01), isNot(sign(input, 0x81)));
    expect(
      sign(request(body: utf8.encode('{}')), 0x81),
      isNot(sign(input, 0x81)),
    );
    final changedEncoding = V5RequestInput(
      url: input.url.replaceFirst('%2f', '%2F'),
      khronos: input.khronos,
      body: input.body,
    );
    expect(sign(changedEncoding, 0x81), isNot(sign(input, 0x81)));
  });

  test('Helios synthetic vector includes caller supplied license', () {
    expect(
      v5Helios(
        khronos: 1700000000,
        appId: '8662',
        licenseId: '123456789',
        nonce: 0x12345678,
      ),
      'eFY0EgTMYoy/WVIGP98S0HJRJuf6FgUcKF0bfCHEJvianKsK',
    );
  });

  test('request owns bytes and hashes the compressed wire entity', () {
    final json = utf8.encode('{"example":true}');
    final compressed = Uint8List.fromList(gzip.encode(json));
    final input = request(body: compressed);
    final stub = md5.convert(compressed).toString().toUpperCase();
    compressed[0] ^= 0xff;
    expect(input.bodyStub, stub);
    expect(input.bodyStub, isNot(md5.convert(json).toString().toUpperCase()));
    expect(() => input.body![0] = 1, throwsUnsupportedError);
    expect(base64Decode(input.argus), [0, 241, 83, 101]);
  });

  test('no entity and empty entity have different body digest semantics', () {
    expect(request().bodyMd5, List.filled(16, 0));
    expect(request().bodyStub, isNull);
    expect(request(body: []).bodyStub, 'D41D8CD98F00B204E9800998ECF8427E');
  });

  test('SM3 uses the encoded query bytes', () {
    final input = V5RequestInput(url: 'https://example.com/?abc', khronos: 1);
    expect(
      input.querySm3.map((v) => v.toRadixString(16).padLeft(2, '0')).join(),
      '66c7f0f462eeedd9d1f2d46bdc10e4e24167c4875cf2f7a2297da02b8f4ba8e0',
    );
  });

  test('invalid encodings and out of range signing inputs fail explicitly', () {
    for (final url in [
      'http://example.com/',
      'https://example.com/?q=未编码',
      'https://example.com/?q=%xx',
      'https://example.com/#fragment',
      'https://user:password@example.com/',
    ]) {
      expect(() => V5RequestInput(url: url, khronos: 1), throwsArgumentError);
    }
    expect(() => V5GorgonMode(256, 1), throwsArgumentError);
    expect(
      () => v5Gorgon(
        request: request(),
        mode: V5GorgonMode(64, 129),
        nonce: -1,
        sdkVersion: 0x040a0300,
      ),
      throwsArgumentError,
    );
    expect(
      () => v5Helios(khronos: 1, appId: 'x', licenseId: '123', nonce: 1),
      throwsArgumentError,
    );
  });
}
