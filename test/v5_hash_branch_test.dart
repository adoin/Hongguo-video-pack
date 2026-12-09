import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/hash_branch.dart';

void main() {
  test(
    'relative branch observes equality and refuses an out-of-bounds target',
    () {
      final r = List.filled(32, BigInt.zero);
      final branch = V5HashBranch.decode(45 | (1 << 22) | (2 << 7) | (1 << 16));
      expect(
        branch.nextOffset(currentOffset: 0, registers: r, programLength: 16),
        8,
      );
      r[1] = BigInt.one;
      expect(
        branch.nextOffset(currentOffset: 0, registers: r, programLength: 16),
        4,
      );
      r[1] = BigInt.zero;
      expect(
        () =>
            branch.nextOffset(currentOffset: 0, registers: r, programLength: 8),
        throwsFormatException,
      );
      expect(() => V5HashBranch.decode(0), throwsUnsupportedError);
    },
  );
  final path = Platform.environment['HONGGUO_V5_BRANCH_VECTORS'];
  test(
    'relative branches match synthetic native control flow',
    () {
      final cases = jsonDecode(File(path!).readAsStringSync()) as List;
      expect(cases.length, greaterThan(100));
      for (final item in cases.cast<Map<String, dynamic>>()) {
        final registers = (item['registers'] as List)
            .map((v) => BigInt.parse(v as String))
            .toList();
        final branch = V5HashBranch.decode(item['word'] as int);
        expect(
          branch.nextOffset(
            currentOffset: item['current'] as int,
            registers: registers,
            programLength: 0x500000,
          ),
          item['next'],
        );
      }
    },
    skip: path == null
        ? 'Explicit local synthetic oracle vectors required.'
        : false,
  );
}
