import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/sdi_token_response.dart';
import 'package:hongguo_studio/data/v5/wire.dart';

void main() {
  test('synthetic native-unpacker vector preserves all five fields', () {
    // Independently checked with official native function 0x27d398. This is
    // synthetic material, not a captured or usable installation ticket.
    final value =
        (WireWriter()
              ..string(1, 'synthetic-ticket')
              ..signed(2, BigInt.from(200))
              ..signed(3, BigInt.from(3000000000))
              ..signed(4, BigInt.from(123))
              ..signed(5, BigInt.from(-5)))
            .finish();
    final response = SdiTokenResponse.decodePlaintext(value);
    expect(response.ticket, 'synthetic-ticket');
    expect(response.statusCode, 200);
    expect(response.field3, BigInt.from(3000000000));
    expect(response.field4, 123);
    expect(response.field5, -5);
    expect(response.accepted, isTrue);
    expect(response.toString(), isNot(contains('synthetic-ticket')));
    response.requireAccepted();
  });

  test('success requires the native accepted status and a nonempty ticket', () {
    for (final code in [0, 200, 201, 202, 204, 400, -200]) {
      for (final ticket in ['', 'synthetic-ticket']) {
        final writer = WireWriter()
          ..string(1, ticket)
          ..signed(2, BigInt.from(code));
        final response = SdiTokenResponse.decodePlaintext(writer.finish());
        final accepted = {200, 202}.contains(code) && ticket.isNotEmpty;
        expect(response.accepted, accepted);
        if (!accepted) {
          expect(response.requireAccepted, throwsA(isA<SdiTokenFailure>()));
        }
      }
    }
  });

  test('proto3 absent scalars default to zero and do not imply success', () {
    final response = SdiTokenResponse.decodePlaintext([0x10, 0xa0, 0x06]);
    expect(response.statusCode, 400);
    expect(response.ticket, isEmpty);
    expect(response.field3, BigInt.zero);
    expect(response.field4, 0);
    expect(response.field5, 0);
    expect(response.accepted, isFalse);
    expect(SdiTokenResponse.decodePlaintext([]).accepted, isFalse);
  });

  test(
    'ambiguity, wrong types, invalid UTF-8 and native/Dart NUL split fail',
    () {
      for (final value in <List<int>>[
        [0x0a, 0x01, 0xff],
        [0x0a, 0x01, 0x00],
        [0x0a, 0x01, 0x61, 0x0a, 0x01, 0x62],
        [0x10, 0x90, 0x03, 0x10, 0x94, 0x03],
        [0x12, 0x01, 0x01],
        [0x10, 0x80],
        [0x10, 0x80, 0x80, 0x80, 0x80, 0x10],
      ]) {
        expect(
          () => SdiTokenResponse.decodePlaintext(value),
          throwsA(
            isA<SdiTokenFailure>().having(
              (e) => e.stage,
              'stage',
              'malformed_plaintext',
            ),
          ),
        );
      }
    },
  );
}
