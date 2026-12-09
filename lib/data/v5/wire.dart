// SPDX-License-Identifier: GPL-3.0-only
// Written against https://protobuf.dev/programming-guides/encoding/.
import 'dart:convert';
import 'dart:typed_data';

final _maxU64 = (BigInt.one << 64) - BigInt.one;

class WireField {
  const WireField(this.number, this.type, this.value);
  final int number, type;
  final Object value;
  BigInt get integer => value as BigInt;
  Uint8List get bytes => value as Uint8List;
}

/// Small bounded protobuf wire reader. Message schemas remain with their owners.
class WireMessage {
  WireMessage._(this.fields);
  final List<WireField> fields;

  factory WireMessage.decode(List<int> input, {int limit = 65536}) {
    if (input.length > limit) throw const FormatException('Wire message limit');
    final cursor = _Cursor(Uint8List.fromList(input));
    final fields = <WireField>[];
    while (!cursor.done) {
      if (fields.length == 1024) {
        throw const FormatException('Wire field limit');
      }
      final key = cursor.varint();
      if (key > BigInt.from(0xffffffff)) {
        throw const FormatException('Invalid wire tag');
      }
      final tag = key.toInt(), number = tag >> 3, type = tag & 7;
      if (number == 0) throw const FormatException('Zero field number');
      switch (type) {
        case 0:
          fields.add(WireField(number, type, cursor.varint()));
        case 1:
          fields.add(WireField(number, type, cursor.take(8)));
        case 2:
          final size = cursor.varint();
          if (size > BigInt.from(limit)) {
            throw const FormatException('Wire payload limit');
          }
          fields.add(WireField(number, type, cursor.take(size.toInt())));
        case 5:
          fields.add(WireField(number, type, cursor.take(4)));
        default:
          throw const FormatException('Unsupported wire type');
      }
    }
    return WireMessage._(List.unmodifiable(fields));
  }

  WireField? optional(int number, int type) {
    final matches = fields.where((f) => f.number == number).toList();
    if (matches.isEmpty) return null;
    if (matches.length != 1 || matches.single.type != type) {
      throw const FormatException('Ambiguous wire field');
    }
    return matches.single;
  }

  WireField required(int number, int type) =>
      optional(number, type) ??
      (throw const FormatException('Missing wire field'));
}

class WireWriter {
  final _bytes = BytesBuilder(copy: false);

  void _varint(BigInt value) {
    if (value.isNegative || value > _maxU64) {
      throw ArgumentError('Value is not uint64');
    }
    while (value >= BigInt.from(128)) {
      _bytes.addByte((value & BigInt.from(127)).toInt() | 128);
      value >>= 7;
    }
    _bytes.addByte(value.toInt());
  }

  void _tag(int number, int type) {
    if (number <= 0 || number > 0x1fffffff) {
      throw ArgumentError('Invalid field number');
    }
    _varint(BigInt.from((number << 3) | type));
  }

  void uint(int number, BigInt value) {
    if (value.isNegative || value > _maxU64) {
      throw ArgumentError('Value is not uint64');
    }
    _tag(number, 0);
    _varint(value);
  }

  void number(int field, int value) => uint(field, BigInt.from(value));

  void signed(int field, BigInt value) {
    final encoded = value.isNegative ? (-value << 1) - BigInt.one : value << 1;
    uint(field, encoded);
  }

  void bytes(int number, List<int> value) {
    _tag(number, 2);
    _varint(BigInt.from(value.length));
    _bytes.add(value);
  }

  void string(int number, String value) => bytes(number, utf8.encode(value));

  void fixed(int number, Uint8List value) {
    if (value.length != 4 && value.length != 8) {
      throw ArgumentError('Fixed fields require 4 or 8 bytes');
    }
    _tag(number, value.length == 4 ? 5 : 1);
    _bytes.add(value);
  }

  Uint8List finish() => _bytes.toBytes();
}

class _Cursor {
  _Cursor(this.data);
  final Uint8List data;
  int at = 0;
  bool get done => at == data.length;

  BigInt varint() {
    var result = BigInt.zero;
    for (var index = 0; index < 10; index++) {
      if (done) throw const FormatException('Truncated varint');
      final byte = data[at++];
      if (index == 9 && byte > 1) {
        throw const FormatException('Varint overflow');
      }
      result |= BigInt.from(byte & 127) << (index * 7);
      if (byte < 128) return result;
    }
    throw const FormatException('Unterminated varint');
  }

  Uint8List take(int size) {
    if (size < 0 || size > data.length - at) {
      throw const FormatException('Truncated wire field');
    }
    final result = Uint8List.sublistView(data, at, at + size);
    at += size;
    return result;
  }
}
