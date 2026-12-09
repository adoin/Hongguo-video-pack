import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/sdk_license.dart';

void main() {
  test(
    'reads a pinned synthetic license and returns copies of decoded bytes',
    () {
      final fixture = _licenseFixture();
      final license = SdkLicense.fromDex(fixture.$1, locator: fixture.$2);
      expect(license.builderArgument, base64.encode([1, 2, 3, 4]));
      expect(license.decodedBytes, [1, 2, 3, 4]);
      license.decodedBytes[0] = 255;
      expect(license.decodedBytes, [1, 2, 3, 4]);
      expect(license.toString(), 'SdkLicense([redacted])');
    },
  );

  test(
    'wrong DEX, locator, and truncated material fail without disclosing bytes',
    () {
      final fixture = _licenseFixture();
      final changed = Uint8List.fromList(fixture.$1)..[112] ^= 1;
      expect(
        () => SdkLicense.fromDex(changed, locator: fixture.$2),
        throwsFormatException,
      );
      expect(() => SdkLicense.fromDex(fixture.$1), throwsFormatException);
      expect(
        () => SdkLicense.fromDex(Uint8List(8), locator: fixture.$2),
        throwsFormatException,
      );
    },
  );

  test('malformed base64 errors do not echo raw material', () {
    final fixture = _licenseFixture(argument: 'secret+A');
    try {
      SdkLicense.fromDex(fixture.$1, locator: fixture.$2);
      fail('Expected invalid material');
    } on FormatException catch (error) {
      expect(error.toString(), isNot(contains('secret+A')));
      expect(error.source, isNull);
    }
  });

  // Entirely synthetic envelopes generated independently in Python and then
  // decoded byte-for-byte by official 7.4.3.32 native code. No official license,
  // key, device identity, or session is embedded in these fixtures.
  for (var index = 0; index < _nativeVectors.length; index++) {
    final vector = _nativeVectors[index];
    test('native-verified synthetic license vector $index', () {
      final decoded = decodeSdkLicenseEnvelope(
        base64.decode(vector.$2),
        appId: vector.$1,
      );
      expect(sha256.convert(decoded.protobufBytes).toString(), vector.$3);
      expect(decoded.licenseId, 123456789);
      expect(decoded.appId, vector.$1);
      expect(decoded.toString(), 'DecodedSdkLicense([redacted])');
      decoded.protobufBytes[0] ^= 1;
      expect(sha256.convert(decoded.protobufBytes).toString(), vector.$3);
    });
  }

  test(
    'verified material object exposes decoded payload without logging it',
    () {
      final vector = _nativeVectors.first;
      final fixture = _licenseFixture(
        argument: vector.$2,
        decodedLength: base64.decode(vector.$2).length,
      );
      final license = SdkLicense.fromDex(fixture.$1, locator: fixture.$2);
      expect(license.decodeForApp(vector.$1).licenseId, 123456789);
      expect(license.toString(), 'SdkLicense([redacted])');
    },
  );

  test(
    'material map requires unambiguous keys, canonical encoding and size',
    () {
      final decoded = decodeSdkLicenseEnvelope(
        base64.decode(_materialMap),
        appId: '8662',
      );
      final material = decoded.requireKeyMaterial('sign_key', length: 32);
      expect(material, List.generate(32, (index) => index));
      material[0] = 255;
      expect(decoded.requireKeyMaterial('sign_key', length: 32).first, 0);
      expect(decoded.hasKeyMaterial('common_key'), false);
      expect(
        () => decoded.requireKeyMaterial('sign_key', length: 16),
        throwsFormatException,
      );
      expect(
        () => decoded.requireKeyMaterial('missing', length: 32),
        throwsFormatException,
      );
      expect(
        () => decodeSdkLicenseEnvelope(
          base64.decode(_duplicateMap),
          appId: '8662',
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'wrong app binding, altered ciphertext and truncated data are rejected',
    () {
      final bytes = base64.decode(_nativeVectors.first.$2);
      expect(
        () => decodeSdkLicenseEnvelope(bytes, appId: '42'),
        throwsFormatException,
      );
      expect(
        () => decodeSdkLicenseEnvelope(
          base64.decode(_wrongBinding),
          appId: '8662',
        ),
        throwsFormatException,
      );
      final changed = Uint8List.fromList(bytes)..[0] ^= 1;
      expect(
        () => decodeSdkLicenseEnvelope(changed, appId: '8662'),
        throwsFormatException,
      );
      expect(
        () => decodeSdkLicenseEnvelope(
          bytes.sublist(0, bytes.length - 1),
          appId: '8662',
        ),
        throwsFormatException,
      );
    },
  );

  final path = Platform.environment['HONGGUO_OFFICIAL_BOOTSTRAP_DEX'];
  test(
    'explicit local official DEX yields a verified opaque license',
    () async {
      final license = SdkLicense.fromDex(await File(path!).readAsBytes());
      expect(license.builderArgument.length, 304);
      expect(license.decodedBytes.length, 228);
      expect(license.toString(), 'SdkLicense([redacted])');
      final decoded = license.decodeForApp('8662');
      expect(decoded.appId, '8662');
      expect(decoded.licenseId, greaterThan(0));
      expect(
        sha256.convert(decoded.protobufBytes).toString(),
        'fd470354631e10e7fa55b04ab7586ec45f7d99c20ec3b0ded706fd230bbcf4b2',
      );
      expect(decoded.requireKeyMaterial('common_key', length: 32).length, 32);
      expect(decoded.requireKeyMaterial('sign_key', length: 32).length, 32);
    },
    skip: path == null
        ? 'Set HONGGUO_OFFICIAL_BOOTSTRAP_DEX; official material is not bundled.'
        : false,
  );
}

(Uint8List, SdkLicenseLocator) _licenseFixture({
  String? argument,
  int decodedLength = 4,
}) {
  final value = ascii.encode(argument ?? base64.encode([1, 2, 3, 4]));
  final dex = Uint8List(128 + value.length + 1);
  dex.setRange(0, 8, ascii.encode('dex\n035\x00'));
  ByteData.sublistView(dex)
    ..setUint32(32, dex.length, Endian.little)
    ..setUint32(40, 0x12345678, Endian.little);
  dex.setRange(128, 128 + value.length, value);
  return (
    dex,
    SdkLicenseLocator(
      dexSha256: sha256.convert(dex).toString(),
      stringOffset: 128,
      stringLength: value.length,
      stringSha256: sha256.convert(value).toString(),
      decodedLength: decodedLength,
    ),
  );
}

const _nativeVectors = <(String, String, String)>[
  (
    '8662',
    'AAAAALjFeiFM/bnhCfNSFnNPH/Lzm7NgUZzJBOXTUll7DeMNUZIUtFJcnk0zE5m0wcjZ6w==',
    '63f46b14cffebd26193f066ff32fa892b62598b30b07f65806969e687d03b436',
  ),
  (
    '8662',
    '/////xtG92dtIjKUxtUPfdaWOdQiCMjbrjvLVS/jnn+XpgAzuoifUFsBZaqxAf16YIrkqg==',
    '3322a21b66f5c43199b78ee666aba1fa3927e26d3fe526e9e2748cdb27391218',
  ),
  (
    '12345',
    'AQACAEz6sPFT5NBDztH1yTWpX8AJ6XuttKiQg5e6sfZWphCVG9YZ7ash+bPovzRjtC/cmdVmTpSK8OHBQeWK6EvZyxw=',
    'a3538df219e70d68c73ea6f0f51568fdc44a3a1a52251a5637b7e3aa7b70cbb7',
  ),
  (
    '42',
    'BQYHCEnoCfSc2mKAfof7q9F51GbPVn9uKgLNlwY4P4vNmxH7ZGqVrhyy7HnJqYwVVKM76Sm0MKKPMIKKIX6e11NWFVo=',
    '603f1f1f991a3a6a973819ae0b81e3251fe8e28b8839ea64895cb18c3a330e98',
  ),
  (
    '8662',
    'DQ4PECFp2IldmR6/tuNsmI6NHj+ekIJca0+cfqAFoyhq8GcDZrk9pJx0qRDiWrEIGcAb6LWLXmNE7s4cyEKxE/TTyum7sjHOUlSWBwx7TPwsjdqydwCQIZiG7vqcZs135qhsLVRT2+kV42XpnKUNpoDYOcKWV/IxrEmVF5LqG1HWWB/g8cdeIRfolIdE420ri8E03AgoKC9bryj44lXx5CwBjwUk3b3N0AoAXMDA0ZyrxNtA',
    '608b2a842c9a4f151e788ce086b5137834941520470fb5cf9ddf864c3b12f598',
  ),
  (
    '12345',
    'FRYXGOzMmfCIpVEIQxnP7etrjQzjkSlw2QG3+0nUCgpN8MTYCPId7ILO5LZ8wiaVVrItvpcaMxAf+PXVpUwzC86BR3d8IsRaMXnzk1sNRM0u6trSzmZei2qWVC4ZSR759w5l4YJdtB4RLqt6Ba/Vu4miHMutFAjX1wkIzqRtD6WarrTYs6xKD6Nq+vs/R/N5oZ/ObWNPfiElXaaHOJ5SVkDnILGNOze1d2q8dEP5UKSGVIBIUq6CotEWMXz7oFeFKXb86Hh+fMUpUdCPXpfv4j7/ifZqGL/XOs4ztXPOD+FFl2wkksUr/ChLagq3Otvdv5Xazgc+8eI+1q2lL1gMoaTZfam6/ffYxkq8J2rutnjdJPvWKf8oksXgw+AqkyPWB+xhVIX5qaBDPqXodgmmEsLYttk=',
    'b524b03aa9cb3275ea612f1b28433b647e85ec6b7ba9a86f88651a25ef9c8d3d',
  ),
];
const _materialMap =
    'QUJDRMsbSyJ2Gx70tv8i7Qrqa2z4MUAopeskfVwWgGDurKamBBJ06AAcfXS9OnyafYZNVV9sab+67B/ro9zeCqZXer75Ho60ZJef4Xuj7G7bng9sdtyjMe2nLB8HSpq56JEB/g==';
const _duplicateMap =
    'QUJDRMsbSyJ2Gx70tv8i7Qrqa2z4MUAopeskfVwWgGDurKamBBJ06AAcfXS9OnyafYZNVQoMoguqDd45zeVeLnNsNH+B3dyuiH/rN7e45lJ/JUiRpPRE97wUvex8XvaaKs2Z417LI8xAS/eE8ChRL8N+lezwsOt5zSq9DRKRE1WgJNEFXA6H9PnI0aRkxaCkrTfPdg==';
const _wrongBinding =
    'QUJDRINY5S75Pc/fguEu0OTnxHfbpEtuWvxTwe6dad99S12+OQoV4G447TuK08Exu8iebg==';
