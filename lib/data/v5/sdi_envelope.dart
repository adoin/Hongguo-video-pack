// SPDX-License-Identifier: GPL-3.0-only
// Schema independently observed in the official app's authorized SDI exchange.
import 'dart:typed_data';

import 'wire.dart';

/// The confirmed outer request schema. Payload encryption is a separate layer.
class SdiRequestEnvelope {
  SdiRequestEnvelope({
    required List<int> encryptedPayload,
    required this.createdAt,
    required this.payloadKind,
  }) : _payload = _copyPayload(encryptedPayload) {
    if (createdAt.millisecondsSinceEpoch < 0 ||
        payloadKind < 0 ||
        payloadKind > 0x7fffffff) {
      throw ArgumentError('Invalid SDI request time or payload kind');
    }
  }

  static const magic = 0x20200422;
  final Uint8List _payload;
  final DateTime createdAt;

  /// The enum selected by the verified SDK configuration, without a default.
  final int payloadKind;

  Uint8List get encryptedPayload => Uint8List.fromList(_payload);

  Uint8List encode() {
    final writer = WireWriter()
      ..signed(1, BigInt.from(magic))
      ..signed(2, BigInt.one)
      ..number(3, payloadKind)
      ..bytes(4, _payload)
      ..signed(5, BigInt.from(createdAt.millisecondsSinceEpoch));
    return writer.finish();
  }
}

/// Outer response only; this object does not establish business success.
///
/// Field 5 is an enum, confirmed from the official protobuf-c descriptor. The
/// historical sample uses enum 2; it must not be interpreted as a success code.
class SdiResponseEnvelope {
  SdiResponseEnvelope._(this.payloadKind, this._payload);

  static const magic = 0x20120312;
  static const maximumBodyBytes = 65536;
  final int payloadKind;
  final Uint8List _payload;

  Uint8List get encryptedPayload => Uint8List.fromList(_payload);

  factory SdiResponseEnvelope.decode({
    required int httpStatus,
    required List<int> body,
  }) {
    if (httpStatus != 200) {
      throw SdiEnvelopeFailure('http_status', httpStatus: httpStatus);
    }
    try {
      final wire = WireMessage.decode(body, limit: maximumBodyBytes);
      if (_signed(wire.required(1, 0).integer) != BigInt.from(magic)) {
        throw const SdiEnvelopeFailure('response_magic');
      }
      if (_signed(wire.required(2, 0).integer) != BigInt.one) {
        throw const SdiEnvelopeFailure('response_version');
      }
      final kind = wire.required(5, 0).integer;
      if (kind > BigInt.from(0x7fffffff)) {
        throw const SdiEnvelopeFailure('payload_kind');
      }
      final payload = wire.required(6, 2).bytes;
      if (payload.isEmpty) {
        throw const SdiEnvelopeFailure('empty_payload');
      }
      return SdiResponseEnvelope._(kind.toInt(), Uint8List.fromList(payload));
    } on FormatException {
      // Never include the original body, signatures or tickets in diagnostics.
      throw const SdiEnvelopeFailure('malformed_response');
    }
  }
}

class SdiEnvelopeFailure implements Exception {
  const SdiEnvelopeFailure(this.stage, {this.httpStatus});
  final String stage;
  final int? httpStatus;

  @override
  String toString() =>
      'SdiEnvelopeFailure($stage'
      '${httpStatus == null ? '' : ', HTTP $httpStatus'})';
}

Uint8List _copyPayload(List<int> value) {
  if (value.isEmpty ||
      value.length > 65000 ||
      value.any((byte) => byte < 0 || byte > 255)) {
    throw ArgumentError('Invalid SDI encrypted payload');
  }
  return Uint8List.fromList(value);
}

BigInt _signed(BigInt value) => (value >> 1) ^ -(value & BigInt.one);
