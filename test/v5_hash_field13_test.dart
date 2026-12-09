import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/hash_field13.dart';

void main() {
  test('unpinned SDK bytes are rejected before interpretation', () {
    expect(
      () => V5Field13Calculator.fromNativeBytes(Uint8List(0)),
      throwsFormatException,
    );
    expect(
      () => V5Field13Calculator.fromNativeBytes(Uint8List(4501136)),
      throwsFormatException,
    );
  });
  final path = Platform.environment['HONGGUO_FIELD13_NATIVE'];
  test(
    'pure Dart F13 matches all sixteen synthetic native selector results',
    () async {
      final material = await File(path!).readAsBytes();
      final calculator = V5Field13Calculator.fromNativeBytes(material);
      // The calculator owns its data copy, not the caller's mutable input buffer.
      material[0] ^= 1;
      for (final vector in _vectors) {
        final query = _bytes(vector.$1), body = _bytes(vector.$2);
        final queryBefore = Uint8List.fromList(query),
            bodyBefore = Uint8List.fromList(body);
        expect(
          calculator.compute(
            querySm3: query,
            bodyMd5: body,
            khronos: vector.$3,
          ),
          _bytes(vector.$4),
        );
        expect(query, queryBefore);
        expect(body, bodyBefore);
      }
      final first = _vectors.first;
      expect(
        calculator.compute(
          querySm3: _bytes(first.$1),
          bodyMd5: _bytes(first.$2),
          khronos: first.$3,
        ),
        _bytes(first.$4),
      );
      expect(
        () => calculator.compute(
          querySm3: Uint8List(31),
          bodyMd5: Uint8List(16),
          khronos: 0,
        ),
        throwsArgumentError,
      );
      expect(
        () => calculator.compute(
          querySm3: Uint8List(32),
          bodyMd5: Uint8List(15),
          khronos: 0,
        ),
        throwsArgumentError,
      );
      expect(
        () => calculator.compute(
          querySm3: Uint8List(32),
          bodyMd5: Uint8List(16),
          khronos: -1,
        ),
        throwsArgumentError,
      );
      expect(
        () => calculator.compute(
          querySm3: Uint8List(32),
          bodyMd5: Uint8List(16),
          khronos: 0x100000000,
        ),
        throwsArgumentError,
      );
      expect(
        () => calculator.compute(
          querySm3: Uint8List(32),
          bodyMd5: Uint8List(16),
          khronos: 0,
          runtimeFlags: {'unverified-name': 1},
        ),
        throwsArgumentError,
      );
    },
    skip: path == null
        ? 'Set HONGGUO_FIELD13_NATIVE to the locally verified SDK; no native/bytecode material is bundled.'
        : false,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

Uint8List _bytes(String text) => Uint8List.fromList([
  for (var i = 0; i < text.length; i += 2)
    int.parse(text.substring(i, i + 2), radix: 16),
]);

// Self-constructed digest/time inputs and independently obtained native
// outputs. These contain no real request, installation identity or session.
const _vectors = <(String, String, int, String)>[
  (
    '018d5922f2d70d686ccc9d84c043a7368072a740d04c9f68337d34ab88552359',
    'a276a44860849c57c817a9d8511f6737',
    1700000000,
    '5bcd5cba0e082883d9a54f30a3ac4dee83361a3d',
  ),
  (
    'cf0c625a444ab0cef8f5fe07f0dd2307eee61cde8207ba921c871c04475d307b',
    'e8fd93db6f559294e14b38e407cc8f37',
    1700000000,
    'a3ff5ee57220655fe21db9f0bc2598ced015e9d6',
  ),
  (
    '929f7f656a127a6c0cc67ccd4f50b05041459f17d54ef105c4c8f4c2dce678c1',
    '8c1d6993f59bc4fbb86f6392362463d9',
    1700000000,
    '259a0aeabe34f419c65d3809d874de510b1696fa',
  ),
  (
    '0d837e9693cac26d876fef302c430f082b96329c738aef1a097129d7b660fb7d',
    'b078e6197d640837afa4d957223ff5fd',
    1700000000,
    'e217f4fbbfa7ee8365c2a86859acbffc9a3d5658',
  ),
  (
    '5fc557f0d6e2cdab13ed9dc45c836a3e4bfe0284fb9054e704437e99c0880aa6',
    'a5d992a7d25faf6c50b74741bdb900ac',
    1700000000,
    '1ad48ca7608b748a0a9bfccaf39b6d2c12af7555',
  ),
  (
    'df8e3ee6bfdeeda55f3917843bffa0f2b71f1a3590682c75dec929de2d87f93c',
    'a28ab11c27d103e04c6c483b3d3c8115',
    1700000000,
    '724db39b82803a66fbf4d9a80449221f4be9554a',
  ),
  (
    'c17efb84cfb799d1e37a47ce49b6993ee092ea9a8117ec0d3d88bea27ccf0f98',
    '5a5c2a98b1570b3a0bcbbe6b209d3ab7',
    1700000000,
    '49cd1a37fc4f42596ac1c637897b907e93e0b9cb',
  ),
  (
    'd3f5e27f1c85495c0c53fc37704c962cc30e6c545939e4027ef02f1d3ea1a0ba',
    '19f6d6680165f511c81cacdf50ca4275',
    1700000001,
    '3638a098862e38e0e73352e697d88c99001cffa7',
  ),
  (
    'a22ae7d29cb91fa943baae8041eee93624b203b9fe1b666eed58cb4de9533d17',
    'd929fd951d696a2384fbcc0b94e1d7d4',
    1700000002,
    'ebbc51cc0b1576a1ccadede45bf1a27500e46314',
  ),
  (
    'bd69eb8bfc2c5e8587ac5b04c6fa5e58c9d9e60500f86a5b39986587123e72ca',
    'cb2c16b721a71ac4f87e24d9c4c444d8',
    1700000006,
    'a600a53d8a0f655bf584d0cf91a25b098a1b49f5',
  ),
  (
    'cc2d8ab4f24fe40c5000d84c0795e1f61f9801cd066b9ff76f7ccf86f35fd815',
    '876522abc924ae0a78b4ce1a18301695',
    1700000007,
    '7175d83107eeea50bcec8b440215794289980d54',
  ),
  (
    '5dfa5d3b15d61aaf705b73087199d6af4a3ece0077ead50bf734a50f26a1829d',
    'c64899df131711b1cccd39b13ecd391c',
    1700000009,
    '9d00c23b43a744108ac755437356215cca9ed784',
  ),
  (
    '128dcbdcbeaf842200db232b107106bc32eef7cf29df42ee97b8cf3e848d42fc',
    '7c5fe1c63cbddeace36384d89cac4739',
    1700000012,
    '55f3da42974e31a0c1162e0db19b3e8108857cf9',
  ),
  (
    'd90517e5f38f38749f560d4b723389e5e25215a12377ad3be84c76593a9a78e5',
    '8fa659b1eb89e23486763304f140fd78',
    1700000016,
    'cfbaf54c1556d223ad283a86f2ad9e23d9d16755',
  ),
  (
    'e93aa11ef1f8737a3e087ba950b747e11291c0b4e98172260840b7a5c701547a',
    'eb667625d41740e451bf3a054c0da964',
    1700000022,
    '473a8b3476594d78308726262a8d49c259b54a67',
  ),
  (
    'f60764795e0788bce257f2494953a55b553f5a4d1cfb74524e684483a5dffe10',
    'e7c71151994217f7ae835dd786108acb',
    1700000042,
    'dcddb7f0ef4bc82a7721588fee6107d04b5a0a50',
  ),
];
