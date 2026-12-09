import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/hash_immediate.dart';

void main() {
  test('decoder rejects invalid width and unsupported operations', () {
    expect(() => V5HashImmediate.decode(-1), throwsArgumentError);
    expect(() => V5HashImmediate.decode(0x100000000), throwsArgumentError);
    expect(() => V5HashImmediate.decode(0), throwsUnsupportedError);
  });
  test('synthetic immediate addition sign extends and wraps at 64 bits', () {
    // ADD-immediate with source zero, destination 3, immediate -1.
    final instruction = V5HashImmediate.decode(
      15 | (3 << 17) | (1023 << 6) | (31 << 26) | (1 << 16),
    );
    expect(instruction.value, -1);
    final registers = List.filled(32, BigInt.zero);
    instruction.apply(registers);
    expect(registers[3], (BigInt.one << 64) - BigInt.one);
  });
  final path = Platform.environment['HONGGUO_V5_IMMEDIATE_VECTORS'];
  test(
    'decoded immediate operations match synthetic native states',
    () {
      final cases = jsonDecode(File(path!).readAsStringSync()) as List;
      expect(cases.length, greaterThan(100));
      for (final item in cases.cast<Map<String, dynamic>>()) {
        final registers = (item['registers'] as List)
            .map((v) => BigInt.parse(v as String))
            .toList();
        final instruction = V5HashImmediate.decode(item['word'] as int);
        expect(instruction.destination, item['destination']);
        instruction.apply(registers);
        expect(
          registers[instruction.destination],
          BigInt.parse(item['expected'] as String),
        );
      }
    },
    skip: path == null
        ? 'Explicit local synthetic oracle vectors required.'
        : false,
  );
}
