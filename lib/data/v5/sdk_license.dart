// SPDX-License-Identifier: GPL-3.0-only
// Locator independently measured in official 7.4.3.32 classes26.dex after
// tracing com.dragon.read.app.launch.task.e3.b -> MSConfig.Builder's second arg.
// The material itself is read from a verified local APK, never bundled here.
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart' as pc;

import 'apk_materials.dart';
import 'wire.dart';

class SdkLicenseLocator {
  const SdkLicenseLocator({
    required this.dexSha256,
    required this.stringOffset,
    required this.stringLength,
    required this.stringSha256,
    required this.decodedLength,
  });
  final String dexSha256, stringSha256;
  final int stringOffset, stringLength, decodedLength;

  static const hongguo74132 = SdkLicenseLocator(
    dexSha256:
        'e556b98ae9f13cadf9c032277d09f1e01746f34633e7f2038a922895beee9a60',
    stringOffset: 2014352,
    stringLength: 304,
    stringSha256:
        '584a01183f1e6783326bff49d4f1319f33fcce678afb93ca0dc8b60a56b65855',
    decodedLength: 228,
  );

  static const hongguo74332 = SdkLicenseLocator(
    dexSha256:
        'b917a21b08c6606ae5141d47abb2f43a9170264b5c9311d229a3c75e8544f001',
    stringOffset: 1936053,
    stringLength: 304,
    stringSha256:
        '584a01183f1e6783326bff49d4f1319f33fcce678afb93ca0dc8b60a56b65855',
    decodedLength: 228,
  );
}

/// Verified local SDK configuration material. Its representation stays redacted.
class SdkLicense {
  SdkLicense._(this._argument, this._decoded);
  final String _argument;
  final Uint8List _decoded;

  String get builderArgument => _argument;
  Uint8List get decodedBytes => Uint8List.fromList(_decoded);

  DecodedSdkLicense decodeForApp(String appId) =>
      decodeSdkLicenseEnvelope(_decoded, appId: appId);

  static Future<SdkLicense> read(
    VerifiedApkMaterials materials, {
    SdkLicenseLocator? locator,
  }) async => fromDex(
    await materials.readBootstrapDex(),
    locator:
        locator ??
        (materials.profile.sha256 == OfficialApkProfile.hongguo74132.sha256
            ? SdkLicenseLocator.hongguo74132
            : SdkLicenseLocator.hongguo74332),
  );

  /// A locator is valid only together with the complete DEX digest. Never scan
  /// arbitrary long base64 strings and guess which one is a license.
  static SdkLicense fromDex(
    Uint8List dex, {
    SdkLicenseLocator locator = SdkLicenseLocator.hongguo74332,
  }) {
    final at = locator.stringOffset, length = locator.stringLength;
    if (dex.length < 112 ||
        ascii.decode(dex.sublist(0, 8), allowInvalid: true) != 'dex\n035\x00' ||
        ByteData.sublistView(dex).getUint32(32, Endian.little) != dex.length ||
        ByteData.sublistView(dex).getUint32(40, Endian.little) != 0x12345678 ||
        sha256.convert(dex).toString() != locator.dexSha256 ||
        at < 112 ||
        length <= 0 ||
        length > 4096 ||
        at + length >= dex.length ||
        dex[at + length] != 0) {
      throw const FormatException('SDK license DEX validation failed');
    }
    final encoded = Uint8List.sublistView(dex, at, at + length);
    if (sha256.convert(encoded).toString() != locator.stringSha256 ||
        encoded.any((byte) => byte > 127)) {
      throw const FormatException('SDK license material integrity mismatch');
    }
    final argument = ascii.decode(encoded);
    if (!RegExp(r'^[A-Za-z0-9+/]+={0,2}$').hasMatch(argument)) {
      throw const FormatException('SDK license material encoding mismatch');
    }
    final Uint8List decoded;
    try {
      decoded = base64.decode(argument);
    } on FormatException {
      // Dart's decoder may include its source in errors; redact it here.
      throw const FormatException('SDK license material encoding mismatch');
    }
    if (decoded.length != locator.decodedLength ||
        base64.encode(decoded) != argument) {
      throw const FormatException('SDK license material size mismatch');
    }
    return SdkLicense._(argument, decoded);
  }

  @override
  String toString() => 'SdkLicense([redacted])';
}

/// Independently reconstructed from official 7.4.3.32 native function 0x28af74.
/// Verified against the official input and six synthetic native executions,
/// including zero/nonzero nonce bytes, different app IDs and payload lengths.
/// This does not execute native code. Input provenance is handled by SdkLicense.
DecodedSdkLicense decodeSdkLicenseEnvelope(
  List<int> envelope, {
  required String appId,
}) {
  if (appId.isEmpty ||
      appId == '0' ||
      appId != appId.trim() ||
      utf8.encode(appId).length > 64) {
    throw ArgumentError('Invalid SDK application ID');
  }
  if (envelope.length < 20 ||
      envelope.length > 65536 ||
      (envelope.length - 4) % 16 != 0) {
    throw const FormatException('Invalid SDK license envelope size');
  }
  try {
    final outer = Uint8List.fromList(envelope);
    final nonce = outer.sublist(0, 4);
    final application = utf8.encode(appId);
    final aesKey = md5.convert([
      ...application,
      ...nonce,
      ...application,
    ]).bytes;
    final aes = pc.ECBBlockCipher(pc.AESEngine())
      ..init(false, pc.KeyParameter(Uint8List.fromList(aesKey)));
    final padded = Uint8List(outer.length - 4);
    for (var at = 0; at < padded.length; at += 16) {
      aes.processBlock(outer, at + 4, padded, at);
    }
    // Validate every padding byte; an incorrect app ID must not silently trim.
    final padding = pc.PKCS7Padding().padCount(padded);
    if (padding > 16) {
      throw const FormatException('Invalid SDK license padding');
    }
    final inner = Uint8List.sublistView(padded, 0, padded.length - padding);
    if (inner.length < 9) {
      throw const FormatException('Invalid SDK license payload size');
    }
    final head = inner.sublist(0, 4);
    final tail = inner.sublist(inner.length - 4);
    final streamKey = sha1.convert([...head, ...application, ...nonce]).bytes;
    final rc4 = pc.RC4Engine()
      ..init(false, pc.KeyParameter(Uint8List.fromList(streamKey)));
    final transformed = rc4.process(inner.sublist(4, inner.length - 4));
    var mask = 0;
    for (final value in [...nonce, ...head, ...tail]) {
      mask ^= value;
    }
    final protobuf = Uint8List(transformed.length);
    for (var at = 0; at < transformed.length; at++) {
      protobuf[at] = transformed[transformed.length - 1 - at] ^ mask;
    }
    return DecodedSdkLicense._parse(protobuf, appId);
  } on FormatException {
    throw const FormatException('Invalid SDK license payload');
  } on ArgumentError {
    throw const FormatException('Invalid SDK license payload');
  }
}

/// Fields 3 and 5 are verified against the official Helios/app-ID consumers.
/// Field 8 is a repeated string key/value message. Other fields retain their
/// numeric schema identifiers until their use is independently established.
class DecodedSdkLicense {
  DecodedSdkLicense._(
    this.licenseId,
    this.appId,
    this._protobuf,
    this._materials,
  );
  final int licenseId;
  final String appId;
  final Uint8List _protobuf;
  final Map<String, String> _materials;

  static DecodedSdkLicense _parse(Uint8List protobuf, String expectedAppId) {
    final message = WireMessage.decode(protobuf);
    final licenseText = utf8.decode(message.required(3, 2).bytes);
    final appId = utf8.decode(message.required(5, 2).bytes);
    if (!RegExp(r'^[0-9]{1,10}$').hasMatch(licenseText) ||
        appId != expectedAppId) {
      throw const FormatException('SDK license binding mismatch');
    }
    final licenseId = int.parse(licenseText);
    if (licenseId <= 0 || licenseId > 0xffffffff) {
      throw const FormatException('Invalid SDK license identifier');
    }
    final materials = <String, String>{};
    for (final field in message.fields.where((field) => field.number == 8)) {
      if (field.type != 2) {
        throw const FormatException('Invalid SDK license material map');
      }
      final entry = WireMessage.decode(field.bytes);
      final key = utf8.decode(entry.required(1, 2).bytes);
      final value = utf8.decode(entry.required(2, 2).bytes);
      if (key.isEmpty ||
          key.length > 128 ||
          value.length > 4096 ||
          materials.containsKey(key)) {
        throw const FormatException('Ambiguous SDK license material map');
      }
      materials[key] = value;
    }
    return DecodedSdkLicense._(
      licenseId,
      appId,
      protobuf,
      Map.unmodifiable(materials),
    );
  }

  Uint8List get protobufBytes => Uint8List.fromList(_protobuf);

  /// Returns a fresh wire view so callers cannot mutate the stored material.
  WireMessage get message => WireMessage.decode(_protobuf);

  bool hasKeyMaterial(String name) => _materials.containsKey(name);

  Uint8List requireKeyMaterial(String name, {required int length}) {
    try {
      final value = _materials[name];
      if (value == null) {
        throw const FormatException('Missing SDK license key material');
      }
      final bytes = base64.decode(value);
      if (bytes.length != length || base64.encode(bytes) != value) {
        throw const FormatException('Invalid SDK license key material');
      }
      return bytes;
    } on FormatException {
      throw const FormatException('Invalid SDK license key material');
    }
  }

  @override
  String toString() => 'DecodedSdkLicense([redacted])';
}
