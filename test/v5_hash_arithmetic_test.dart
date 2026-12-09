import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/hash_arithmetic.dart';

void main() {
  List<BigInt> state() => List.filled(32, BigInt.zero);
  test('64-bit wrap and 32-bit signed results are distinct', () {
    final r = state();
    r[2] = (BigInt.one << 64) - BigInt.one;
    r[3] = BigInt.one;
    applyV5HashArithmetic(operation: 14, a: 2, b: 4, c: 3, d: 0, registers: r);
    expect(r[4], BigInt.zero);
    r[2] = BigInt.from(0x7fffffff);
    applyV5HashArithmetic(operation: 51, a: 4, b: 0, c: 2, d: 3, registers: r);
    expect(r[4], BigInt.parse('ffffffff80000000', radix: 16));
  });
  test(
    'shift counts use low bits before converting unsigned 64-bit values',
    () {
      final r = state();
      r[2] = (BigInt.one << 63) | BigInt.from(4);
      r[3] = BigInt.one;
      applyV5HashArithmetic(
        operation: 58,
        a: 2,
        b: 3,
        c: 4,
        d: 0,
        registers: r,
      );
      expect(r[4], BigInt.from(16));
      expect(
        () => applyV5HashArithmetic(
          operation: 999,
          a: 0,
          b: 0,
          c: 0,
          d: 0,
          registers: r,
        ),
        throwsUnsupportedError,
      );
    },
  );
  final vectors = Platform.environment['HONGGUO_V5_ALU_VECTORS'];
  test(
    'independent arithmetic matches synthetic native execution states',
    () {
      final cases = jsonDecode(File(vectors!).readAsStringSync()) as List;
      expect(cases.length, greaterThan(200));
      for (final item in cases.cast<Map<String, dynamic>>()) {
        final r = (item['registers'] as List)
            .map((v) => BigInt.parse(v as String))
            .toList();
        final args = (item['operands'] as List).cast<int>();
        applyV5HashArithmetic(
          operation: item['operation'] as int,
          a: args[0],
          b: args[1],
          c: args[2],
          d: args[3],
          registers: r,
        );
        expect(
          r[item['destination'] as int],
          BigInt.parse(item['expected'] as String),
        );
      }
    },
    skip: vectors == null
        ? 'Explicit local synthetic oracle vectors required.'
        : false,
  );
}
