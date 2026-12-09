import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/sdi_payload.dart';
import 'package:hongguo_studio/data/v5/sdi_token_response.dart';
import 'package:hongguo_studio/data/v5/wire.dart';

class _ZeroRandom implements Random {
  @override
  bool nextBool() => false;
  @override
  double nextDouble() => 0;
  @override
  int nextInt(int max) => 0;
}

Uint8List _hex(String value) => Uint8List.fromList([
  for (var i = 0; i < value.length; i += 2)
    int.parse(value.substring(i, i + 2), radix: 16),
]);

void main() {
  final syntheticKey = List.generate(32, (i) => i + 1);
  final codec = SdiType2Codec(
    commonKey: syntheticKey,
    randomness: _ZeroRandom(),
  );
  const encodeVectors = [
    (
      1,
      '00000000',
      'b47de54e1c578f25f3a9b2b97dbce6ddac01926f86425974ffbb69085f44c5ba',
    ),
    (
      4,
      '01000000',
      '6aa68bedbc011ad2e173e720f2c5b39df7667a94f9189c02b638f852ded17396',
    ),
    (
      17,
      '02000000',
      '284b6dfe7e35cd195c5558b2b8c18319d582129ccce8b3eda3c657f5c726d368',
    ),
    (
      30,
      '03000000',
      'd8af4e8c4331f62069b761b9a2230be6f3973196e799adb2eec6e7bf48452149',
    ),
    (
      257,
      '04000000',
      'ffff6686c305879d7aff3d5be72ea63dba7e01426bfd0b58c9e1bad83f39ccc5',
    ),
    (
      17,
      'ffffffff',
      'b8a4b31ebe0debf7c85e30cb8a6e48f93b20ad94ba5a31ced909d3a57a0d7d1b',
    ),
    (
      17,
      '00000080',
      '04982d3c1c15a52dc6eaf093594aeae548916ed76bd4492d0b61a3dde4edad59',
    ),
  ];
  for (final (length, nonce, digest) in encodeVectors) {
    test('independent native-validated encoding n=$length nonce=$nonce', () {
      final source = List.generate(length, (i) => i * 29 & 255);
      final encrypted = codec.encode(source, nonce: _hex(nonce));
      expect(sha256.convert(encrypted).toString(), digest);
      expect(codec.decode(encrypted, payloadKind: 2), source);
    });
  }

  // Inner frames produced by the official native encoder with synthetic bytes.
  // The outer AES uses the synthetic key 01..20, not SDK license material.
  const decodeVectors = [
    (1, 'c8e80ba6926bacbf916b0fc36aaeea12192083cd2d3b5c7941a659d1a2793b9d'),
    (
      30,
      '1103a3efb7d251264fbddb77d71ea168b058d20438fc56d8ad122856cecd072d'
          '61669158e2c11bda20d1d12dd5cfe45af24fa56e1a7d7306682c20d4e9ca8ec9',
    ),
    (
      100,
      '8e1fed15308e19278732aa4b94e9ff455d1defaa11c65ae955a63bead9ef1202'
          'de2361bbef231850665c9554c3e3167d9ef30a30aed765cc6cdd817e6230d6a5'
          'dacfb20b2596ff8c459005fac3f4550888242df0ee77dff8286f028b413ded5e'
          'e236ba7877fb64961e96aed1ca4932fb4b0e070edc8eefe3cf3e90521946e6f'
          'e5658bbe06557860b038bfdcddb2ad768',
    ),
  ];
  for (final (length, ciphertext) in decodeVectors) {
    test('decodes independently captured synthetic native frame n=$length', () {
      expect(
        codec.decode(_hex(ciphertext), payloadKind: 2),
        List.generate(length, (i) => i),
      );
    });
  }

  List<int> response(List<int> cipher, {int kind = 2}) =>
      (WireWriter()
            ..signed(1, BigInt.from(0x20120312))
            ..signed(2, BigInt.one)
            ..number(5, kind)
            ..bytes(6, cipher))
          .finish();

  test(
    'outer request joins codec and accepted inner response without identities',
    () {
      final plaintext =
          (WireWriter()
                ..string(1, 'synthetic-ticket')
                ..signed(2, BigInt.from(202)))
              .finish();
      final time = DateTime.utc(2026, 1, 1);
      final request = WireMessage.decode(
        codec.encodeRequest(plaintext, nonce: [1, 2, 3, 4], createdAt: time),
      );
      expect(request.required(3, 0).integer, BigInt.two);
      expect(
        request.required(5, 0).integer,
        BigInt.from(time.millisecondsSinceEpoch) << 1,
      );
      final result = codec.decodeResponse(
        httpStatus: 200,
        body: response(request.required(4, 2).bytes),
      );
      expect(result.statusCode, 202);
      expect(result.ticket, 'synthetic-ticket');
      expect(result.toString(), isNot(contains('synthetic-ticket')));
    },
  );

  test('HTTP 200 does not turn a rejected token response into a session', () {
    final failed = (WireWriter()..signed(2, BigInt.from(400))).finish();
    final body = response(codec.encode(failed, nonce: [3, 2, 1, 0]));
    expect(
      () => codec.decodeResponse(httpStatus: 200, body: body),
      throwsA(isA<SdiTokenFailure>().having((e) => e.statusCode, 'code', 400)),
    );
  });

  test(
    'unsupported kinds, malformed ciphertext and wrong material fail closed',
    () {
      final cipher = _hex(decodeVectors.first.$2);
      expect(
        () => codec.decode(cipher, payloadKind: 1),
        throwsA(isA<SdiPayloadFailure>()),
      );
      for (final value in <List<int>>[
        [],
        [1, 2, 3],
        [-1],
        List.filled(65001, 0),
      ]) {
        expect(
          () => codec.decode(value, payloadKind: 2),
          throwsA(isA<SdiPayloadFailure>()),
        );
      }
      final wrong = SdiType2Codec(commonKey: List.filled(32, 1));
      expect(
        () => wrong.decode(cipher, payloadKind: 2),
        throwsA(isA<SdiPayloadFailure>()),
      );
      expect(() => codec.encode([1], nonce: [1]), throwsArgumentError);
      expect(() => SdiType2Codec(commonKey: [1]), throwsArgumentError);
    },
  );

  test('untrusted declared size and excessive inflate output are bounded', () {
    // Independently generated malformed encrypted frames with synthetic key.
    const tooLarge =
        'bc44e98b6e2ce202a48eedc256087dc9df6f1b53a5c4d08f5809875014955aa5';
    const expanding =
        'f13874b445892112874d4977105b0847afab1a1b8aec388edc5e3be8530f379b'
        'aabc84d8b531e42a0c18a5d5013e722cd5817180a5d893e3f5c5dcb4e1930cfe3c'
        '024660ca557e7997858ee21545bb5a0d1d020ce88a031e6d25f69d707ea24af5'
        'dd32ba484a0a4265ec0862385961a19b8ea5971f87ced812852a4b51f020717a2'
        'f71018042e0e2c3c5592d577be40f3ee8152f5315668dd17cb949268870d694a3'
        '97fe828f1da4eaddab863aa43ac0e31585775141a3a1285abd1a11807bf3b7efc'
        '92f51ddf382fde78cc9fc4a7b9e957c1576f0000db7d95797aff3549c6b9b2436'
        '8b5b384bdbabe8698626473cd9eba440ad071f510b8f057b21454f009e84e3888'
        'f60dc4408ba4fd8163dc8511fdf71b5f4af3acfaedf545cd44d7fc1a33ff29fc'
        '66321ac4ef67b48f6f7341b22d60328654f9c3efdc48b3b7fc4ce3a79daf850e'
        'fcb17e2421296f37b3c39125b';
    for (final value in [tooLarge, expanding]) {
      expect(
        () => codec.decode(_hex(value), payloadKind: 2),
        throwsA(
          isA<SdiPayloadFailure>().having(
            (e) => e.stage,
            'stage',
            'plaintext_size',
          ),
        ),
      );
    }
  });
}
