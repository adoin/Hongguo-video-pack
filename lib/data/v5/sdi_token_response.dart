// SPDX-License-Identifier: GPL-3.0-only
// Schema independently recovered from the official protobuf-c descriptor at
// 0x3d1540 and checked using synthetic inputs against its native unpacker.
import 'dart:convert';

import 'wire.dart';

/// Decrypted SDI response. This parser does not perform payload decryption.
class SdiTokenResponse {
  const SdiTokenResponse._({
    required this.ticket,
    required this.statusCode,
    required this.field3,
    required this.field4,
    required this.field5,
  });

  final String ticket;
  final int statusCode;

  /// These three scalars have confirmed wire types but unconfirmed meanings.
  /// In particular, none is currently treated as an expiry or refresh interval.
  final BigInt field3;
  final int field4, field5;

  factory SdiTokenResponse.decodePlaintext(List<int> body) {
    try {
      final message = WireMessage.decode(body);
      final encodedTicket = message.optional(1, 2)?.bytes;
      final ticket = encodedTicket == null ? '' : utf8.decode(encodedTicket);
      // The official success branch uses a C string length. Embedded NULs
      // would create different values in native and Dart consumers.
      if (ticket.contains('\u0000')) {
        throw const FormatException('NUL in SDI ticket');
      }
      return SdiTokenResponse._(
        ticket: ticket,
        statusCode: _sint32(message, 2),
        field3: _sint(message.optional(3, 0)?.integer ?? BigInt.zero),
        field4: _sint32(message, 4),
        field5: _sint32(message, 5),
      );
    } on FormatException {
      throw const SdiTokenFailure('malformed_plaintext');
    }
  }

  /// Official refresh branch: (status | 2) == 202 and a nonempty C string.
  bool get accepted =>
      (statusCode == 200 || statusCode == 202) && ticket.isNotEmpty;

  void requireAccepted() {
    if (!accepted) throw SdiTokenFailure('rejected', statusCode: statusCode);
  }

  @override
  String toString() => 'SdiTokenResponse(statusCode: $statusCode)';
}

class SdiTokenFailure implements Exception {
  const SdiTokenFailure(this.stage, {this.statusCode});
  final String stage;
  final int? statusCode;

  @override
  String toString() =>
      'SdiTokenFailure($stage${statusCode == null ? '' : ', code $statusCode'})';
}

BigInt _sint(BigInt value) => (value >> 1) ^ -(value & BigInt.one);

int _sint32(WireMessage message, int field) {
  final raw = message.optional(field, 0)?.integer ?? BigInt.zero;
  if (raw > BigInt.from(0xffffffff)) {
    throw const FormatException('SDI sint32 overflow');
  }
  return _sint(raw).toInt();
}
