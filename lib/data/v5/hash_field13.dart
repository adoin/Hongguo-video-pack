// SPDX-License-Identifier: GPL-3.0-only
// Independent F13-only interpreter, verified against synthetic official runs.
// The pinned SDK is data, never a native library loaded into this process.
// No SDK bytecode or keys are distributed in this source or application assets.
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'apk_materials.dart';
import 'hash_arithmetic.dart';
import 'hash_bitfield.dart';
import 'hash_branch.dart';
import 'hash_immediate.dart';
import 'hash_memory_instruction.dart';

const _base = 0x40000000;
const _heapBase = 0x60000000;
const _stackBase = 0x70000000;
const _stop = 0x7f000000;
const _bridge = _base + 0x2abe04;
final _mask64 = (BigInt.one << 64) - BigInt.one;
final _mask32 = BigInt.from(0xffffffff);

/// Reusable immutable SDK data plus generated CRC lookup-table cache.
/// Construct/run inside a worker isolate: cold table generation is CPU work.
/// Unverified instructions/helpers fail closed; selector paths are bounded.
final class V5Field13Calculator {
  V5Field13Calculator._(this._sdk);
  final _SdkImage _sdk;
  final Map<int, Uint8List> _tables = {};

  static Future<V5Field13Calculator> fromMaterials(
    VerifiedApkMaterials materials,
  ) async =>
      V5Field13Calculator.fromNativeBytes(await materials.readNativeLibrary());

  factory V5Field13Calculator.fromNativeBytes(Uint8List bytes) {
    if (bytes.length != 4501136 ||
        sha256.convert(bytes).toString() !=
            'c6831ab265a0cb76dacfa3b7041e9ea0f706490106a74e12f39058671cc14fe3') {
      throw const FormatException('Unsupported F13 SDK material');
    }
    return V5Field13Calculator._(_SdkImage.parse(bytes));
  }

  Uint8List compute({
    required Uint8List querySm3,
    required Uint8List bodyMd5,
    required int khronos,
    Map<String, int> runtimeFlags = const {},
  }) {
    if (querySm3.length != 32 ||
        bodyMd5.length != 16 ||
        khronos < 0 ||
        khronos > 0xffffffff) {
      throw ArgumentError('F13 requires 32/16-byte digests and uint32 time');
    }
    if (runtimeFlags.length > 32 ||
        runtimeFlags.entries.any(
          (entry) =>
              !RegExp(r'^[0-9a-f]{32}$').hasMatch(entry.key) ||
              entry.value < -0x80000000 ||
              entry.value > 0x7fffffff,
        )) {
      throw ArgumentError('Invalid F13 runtime flags');
    }
    return _Machine(
      _sdk,
      _tables,
      Map.of(runtimeFlags),
    ).compute(querySm3, bodyMd5, khronos);
  }
}

final class _Section {
  const _Section(this.type, this.offset, this.size, this.link);
  final int type, offset, size, link;
}

final class _SdkImage {
  _SdkImage(this.image, this.imports);
  final Uint8List image;
  final Map<int, String> imports;

  factory _SdkImage.parse(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    int u16(int at) => data.getUint16(at, Endian.little);
    int u32(int at) => data.getUint32(at, Endian.little);
    int u64(int at) => data.getUint64(at, Endian.little);
    if (u32(0) != 0x464c457f ||
        bytes[4] != 2 ||
        bytes[5] != 1 ||
        u16(18) != 183) {
      throw const FormatException('Invalid pinned F13 ELF');
    }
    final image = Uint8List(0x480000);
    final imageData = ByteData.sublistView(image);
    final phoff = u64(32), phsize = u16(54), phcount = u16(56);
    if (phsize != 56 || phcount > 32) {
      throw const FormatException('Invalid ELF program headers');
    }
    for (var i = 0; i < phcount; i++) {
      final at = phoff + i * phsize;
      if (u32(at) != 1) continue;
      final source = u64(at + 8), address = u64(at + 16), size = u64(at + 32);
      if (source + size > bytes.length ||
          address + u64(at + 40) > image.length) {
        throw const FormatException('ELF data exceeds pinned image');
      }
      image.setRange(address, address + size, bytes, source);
    }
    final shoff = u64(40), shsize = u16(58), shcount = u16(60);
    if (shsize != 64 || shcount > 128) {
      throw const FormatException('Invalid ELF sections');
    }
    final sections = <_Section>[];
    for (var i = 0; i < shcount; i++) {
      final at = shoff + i * shsize;
      sections.add(
        _Section(u32(at + 4), u64(at + 24), u64(at + 32), u32(at + 40)),
      );
    }
    final symbols = sections.singleWhere((section) => section.type == 11);
    final strings = sections[symbols.link];
    final addresses = <BigInt>[];
    final imports = <int, String>{};
    for (var i = 0; i < symbols.size ~/ 24; i++) {
      final at = symbols.offset + i * 24;
      if (u16(at + 6) == 0) {
        final token = 0x7e000000 + i * 16;
        addresses.add(BigInt.from(token));
        var nameAt = strings.offset + u32(at);
        final name = <int>[];
        while (nameAt < strings.offset + strings.size &&
            bytes[nameAt] != 0 &&
            name.length < 128) {
          name.add(bytes[nameAt++]);
        }
        imports[token] = String.fromCharCodes(name);
      } else {
        addresses.add(BigInt.from(_base + u64(at + 8)));
      }
    }
    for (final section in sections.where((section) => section.type == 4)) {
      for (
        var at = section.offset;
        at < section.offset + section.size;
        at += 24
      ) {
        final target = u64(at), info = u64(at + 8), kind = info & 0xffffffff;
        final addend = BigInt.from(data.getInt64(at + 16, Endian.little));
        final BigInt value;
        if (kind == 1027) {
          value = BigInt.from(_base) + addend;
        } else if ({257, 1025, 1026}.contains(kind)) {
          value = addresses[info >> 32] + addend;
        } else {
          throw const FormatException('Unsupported F13 relocation');
        }
        if (target < 0 || target + 8 > image.length) {
          throw const FormatException('Invalid F13 relocation');
        }
        _put64(imageData, target, value);
      }
    }
    // Headers/symbols are parsed above. Retain only the explicit data regions;
    // ARM code bytes are not even present in the interpreter's retained image.
    image.fillRange(0, 0x663b0, 0);
    image.fillRange(0x12a340, 0x3c4ef0, 0);
    return _SdkImage(image, Map.unmodifiable(imports));
  }
}

final class _Memory {
  _Memory(Uint8List source) : image = Uint8List.fromList(source);
  final Uint8List image;
  final heap = Uint8List(1024 * 1024);
  final stack = Uint8List(1024 * 1024);
  int nextHeap = _heapBase;

  (ByteData, int) _region(int address, int size, {bool write = false}) {
    if (size < 0 || size > 65536) {
      throw const FormatException('F13 memory access limit');
    }
    if (address >= _base && address + size <= _base + image.length) {
      final at = address - _base;
      // Only SDK data, not ARM instruction bytes, may be read. Mutable image
      // bytes are restricted to the owned empty-config and F13 scratch globals.
      final readable =
          (at >= 0x663b0 && at + size <= 0x12a340) || at >= 0x3c4ef0;
      final writable =
          (at >= 0x452920 && at + size <= 0x45292c) ||
          (at >= 0x462880 && at + size <= 0x462a68);
      if (!readable || (write && !writable)) {
        throw const FormatException('F13 SDK data boundary');
      }
      return (ByteData.sublistView(image), at);
    }
    for (final region in [(_heapBase, heap), (_stackBase, stack)]) {
      if (address >= region.$1 &&
          address + size <= region.$1 + region.$2.length) {
        return (ByteData.sublistView(region.$2), address - region.$1);
      }
    }
    throw const FormatException('F13 virtual memory boundary');
  }

  Uint8List read(int address, int size) {
    final (data, at) = _region(address, size);
    return Uint8List.fromList(
      data.buffer.asUint8List(data.offsetInBytes + at, size),
    );
  }

  void write(int address, List<int> bytes) {
    final (data, at) = _region(address, bytes.length, write: true);
    data.buffer
        .asUint8List(data.offsetInBytes + at, bytes.length)
        .setAll(0, bytes);
  }

  BigInt get(int address, [int size = 8]) {
    final (data, at) = _region(address, size);
    return switch (size) {
      1 => BigInt.from(data.getUint8(at)),
      2 => BigInt.from(data.getUint16(at, Endian.little)),
      4 => BigInt.from(data.getUint32(at, Endian.little)),
      8 =>
        BigInt.from(data.getUint32(at, Endian.little)) |
            (BigInt.from(data.getUint32(at + 4, Endian.little)) << 32),
      _ => throw const FormatException('Invalid F13 access width'),
    };
  }

  int integer(int address, [int size = 8]) => get(address, size).toInt();
  void put(int address, BigInt value, [int size = 8]) {
    final (data, at) = _region(address, size, write: true);
    switch (size) {
      case 1:
        data.setUint8(at, (value & BigInt.from(255)).toInt());
      case 2:
        data.setUint16(at, (value & BigInt.from(65535)).toInt(), Endian.little);
      case 4:
        data.setUint32(at, (value & _mask32).toInt(), Endian.little);
      case 8:
        _put64(data, at, value);
      default:
        throw const FormatException('Invalid F13 access width');
    }
  }

  void putInt(int address, int value, [int size = 8]) =>
      put(address, BigInt.from(value), size);
  int alloc(int size) {
    if (size < 0 || size > 65536) {
      throw const FormatException('F13 allocation limit');
    }
    final address = nextHeap;
    nextHeap += size < 16 ? 16 : (size + 15) & ~15;
    if (nextHeap > _heapBase + heap.length) {
      throw const FormatException('F13 heap exhausted');
    }
    return address;
  }

  Uint8List cString(int address) {
    final bytes = BytesBuilder(copy: false);
    for (var i = 0; i < 4096; i++) {
      final value = integer(address + i, 1);
      if (value == 0) return bytes.takeBytes();
      bytes.addByte(value);
    }
    throw const FormatException('F13 string limit');
  }

  int arguments(List<int> values) {
    final address = alloc(values.length * 8);
    for (var i = 0; i < values.length; i++) {
      putInt(address + i * 8, values[i]);
    }
    return address;
  }

  void byteArray(int object, List<int> bytes) {
    final pointer = alloc(bytes.length + 1);
    write(pointer, [...bytes, 0]);
    putInt(object, _base + 0x3c8288);
    putInt(object + 8, bytes.length + 1, 4);
    putInt(object + 12, bytes.length, 4);
    putInt(object + 16, pointer);
  }
}

void _put64(ByteData data, int at, BigInt value) {
  final word = value & _mask64;
  data.setUint32(at, (word & _mask32).toInt(), Endian.little);
  data.setUint32(at + 4, (word >> 32).toInt(), Endian.little);
}

int _address(BigInt value) {
  final normalized = value & _mask64;
  if (normalized > BigInt.from(0x7fffffff)) {
    throw const FormatException('F13 address outside model');
  }
  return normalized.toInt();
}

final class _Machine {
  _Machine(this.sdk, this.tables, this.flags) : memory = _Memory(sdk.image) {
    // Explicit virtual JNI layout used by the native fixture runs. These
    // are non-executable tokens. No JVM, Android object, or host API is called.
    environment = memory.alloc(8);
    final table = memory.alloc(64 * 8);
    memory.putInt(environment, table);
    memory.putInt(table + 61 * 8, 0x7e0043d0);
    memory.putInt(table + 62 * 8, 0x7e0043e0);
    final context = memory.alloc(256);
    memory.putInt(_base + 0x452920, context);
    memory.putInt(_base + 0x452928, 0x0101, 4);
  }
  final _SdkImage sdk;
  final Map<int, Uint8List> tables;
  final Map<String, int> flags;
  final _Memory memory;
  late final int environment;
  int steps = 0, depth = 0;
  final Map<int, Object> decoded = {};

  Uint8List compute(Uint8List query, Uint8List body, int timestamp) {
    final data = Uint8List(52)
      ..setAll(0, query)
      ..setAll(32, body);
    ByteData.sublistView(data).setUint32(48, timestamp, Endian.little);
    final object = memory.alloc(32), output = memory.alloc(32);
    memory.byteArray(object, data);
    var selector = 0x20230928;
    for (var i = 0; i < data.length; i++) {
      selector =
          (i.isEven
              ? (selector >> 4) ^ selector ^ (selector << 6) ^ data[i]
              : ~((selector >> 7) ^ selector ^ (data[i] | (selector << 12)))) &
          0xffffffff;
    }
    run(
      0xa6d20,
      memory.arguments([output, object, selector & 15, timestamp]),
      0x3d6830,
      0x3d6ac0,
    );
    if (memory.integer(output + 12, 4) != 20) {
      throw const FormatException('Unexpected F13 output');
    }
    return memory.read(memory.integer(output + 16), 20);
  }

  void run(int entry, int arguments, int constants, int functions) {
    const ends = {
      0xa6d20: 0xedda0,
      0xedda0: 0xee450,
      0xee450: 0xee840,
      0xee840: 0xeeef0,
      0xeeef0: 0xef2e0,
      0xef2e0: 0xef990,
      0xef990: 0xefd80,
      0xefd80: 0xf0400,
      0xf0400: 0xf07f0,
      0xf07f0: 0xf0ea0,
      0xf0ea0: 0xf1290,
      0xf1290: 0xf1940,
      0xf1940: 0xf1d28,
    };
    final end = ends[entry];
    if (end == null || depth >= 3) {
      throw const FormatException('Unverified F13 entry');
    }
    depth++;
    final registers = List<BigInt>.filled(32, BigInt.zero);
    final r = registers;
    r[4] = BigInt.from(arguments);
    r[5] = BigInt.from(constants == 0 ? 0 : _base + constants);
    r[6] = BigInt.from(functions == 0 ? 0 : _base + functions);
    r[7] = BigInt.from(_bridge);
    r[29] = BigInt.from(_stackBase + memory.stack.length - depth * 0x10000);
    r[31] = BigInt.from(_stop);
    var pc = _base + entry;
    var high = BigInt.zero;
    try {
      while (true) {
        if (++steps > 1100000 ||
            pc < _base + entry ||
            pc >= _base + end ||
            pc % 4 != 0) {
          throw const FormatException('F13 program budget or boundary');
        }
        final word = memory.integer(pc, 4), operation = word & 63;
        final a = (word >> 12) & 31, b = (word >> 17) & 31;
        final c = (word >> 22) & 31, d = (word >> 27) & 31;
        var next = pc + 4;
        if (const {
          24,
          26,
          1,
          22,
          40,
          16,
          61,
          31,
          47,
          63,
          55,
          33,
        }.contains(operation)) {
          final instruction =
              decoded.putIfAbsent(
                    word,
                    () => V5HashMemoryInstruction.decode(word),
                  )
                  as V5HashMemoryInstruction;
          final value = instruction.valueRegister;
          if (instruction.isComparison) {
            r[value] = instruction.comparisonResult(
              r[instruction.baseRegister],
            );
          } else {
            final address = _address(
              r[instruction.baseRegister] + BigInt.from(instruction.offset),
            );
            if (instruction.isStore) {
              memory.put(address, r[value], instruction.accessBytes);
            } else if (instruction.isMergedLoad) {
              r[value] = instruction.mergeWord(
                alignedWord: memory.integer(address & ~3, 4),
                previousValue: r[value],
                byteOffset: address & 3,
              );
            } else {
              final loaded = memory.get(address, instruction.accessBytes);
              r[value] =
                  (operation == 1 || operation == 61
                      ? loaded.toSigned(instruction.accessBytes * 8)
                      : loaded) &
                  _mask64;
            }
          }
        } else if (operation == 28 || operation == 49) {
          final int source, destination, immediate;
          if (operation == 28) {
            source = ((word >> 17) & 15) | ((word >> 27) & 16);
            destination = ((word >> 7) & 15) | ((word >> 12) & 16);
            immediate =
                ((word >> 26) & 31) |
                ((word >> 6) & 0x3e0) |
                ((word >> 11) & 0x7c00) |
                ((word << 9) & 0x8000);
          } else {
            source = ((word >> 22) & 15) | ((word >> 27) & 16);
            destination = ((word >> 12) & 15) | ((word >> 17) & 16);
            immediate =
                ((word >> 16) & 31) |
                ((word >> 21) & 0x3e0) |
                ((word << 4) & 0xfc00);
          }
          final address = _address(
            r[source] + BigInt.from(immediate.toSigned(16)),
          );
          final alignment = address & 7, shift = alignment * 8;
          final loaded = memory.get(address & ~7);
          if (operation == 28) {
            r[destination] = alignment == 7
                ? loaded
                : ((r[destination] & ((_mask64 >> 8) >> shift)) |
                          (loaded << (56 - shift))) &
                      _mask64;
          } else {
            r[destination] = alignment == 0
                ? loaded
                : ((r[destination] & ((_mask64 << (64 - shift)) & _mask64)) |
                      (loaded >> shift));
          }
        } else if (operation == 62 || operation == 19) {
          final int source, valueRegister, immediate;
          if (operation == 62) {
            source = (word >> 27) & 31;
            valueRegister = ((word >> 12) & 15) | ((word >> 22) & 16);
            immediate = ((word >> 16) & 1023) | ((word << 4) & 0xfc00);
          } else {
            source = ((word >> 7) & 15) | ((word >> 27) & 16);
            valueRegister = ((word >> 12) & 15) | ((word >> 2) & 16);
            immediate = ((word >> 16) & 0x7fff) | ((word << 4) & 0x8000);
          }
          final address = _address(
            r[source] + BigInt.from(immediate.toSigned(16)),
          );
          final alignment = address & 7, shift = alignment * 8;
          final old = memory.get(address & ~7);
          final BigInt value;
          if (operation == 62) {
            value = alignment == 7
                ? r[valueRegister]
                : (old & ((BigInt.from(-256) << shift) & _mask64)) |
                      (r[valueRegister] >> (56 - shift));
          } else {
            value = alignment == 0
                ? r[valueRegister]
                : (old & (_mask64 >> (64 - shift))) |
                      ((r[valueRegister] << shift) & _mask64);
          }
          memory.put(address & ~7, value);
        } else if (const {15, 52, 53, 48, 6, 59}.contains(operation)) {
          (decoded.putIfAbsent(word, () => V5HashImmediate.decode(word))
                  as V5HashImmediate)
              .apply(r);
        } else if (operation == 20 || operation == 45) {
          final branch =
              decoded.putIfAbsent(word, () => V5HashBranch.decode(word))
                  as V5HashBranch;
          next =
              _base +
              entry +
              branch.nextOffset(
                currentOffset: pc - _base - entry,
                registers: r,
                programLength: end - entry,
              );
        } else if (operation == 29 || operation == 43) {
          final source = ((word >> 7) & 15) | ((word >> 27) & 16);
          final immediate = operation == 29
              ? ((word >> 11) & 31) |
                    ((word >> 21) & 0x3e0) |
                    ((word >> 11) & 0x7c00) |
                    ((word >> 1) & 0x8000)
              : ((word >> 11) & 1023) |
                    ((word >> 16) & 0x7c00) |
                    ((word >> 6) & 0x8000);
          final condition = operation == 29
              ? r[source].toSigned(64) <= BigInt.zero
              : r[source].toSigned(64) > BigInt.zero;
          if (condition) {
            next += immediate.toSigned(16) * 4;
          }
        } else if (operation == 13) {
          final offset =
              ((word >> 11) & 31) |
              ((word >> 1) & 0x3e0) |
              ((word >> 6) & 0x7c00) |
              ((word >> 11) & 0xf8000) |
              ((word >> 1) & 0x1f00000) |
              ((word >> 6) & 0x2000000);
          next = _base + entry + offset * 4;
        } else if (operation == 4) {
          final sub = (word >> 6) & 63;
          if (sub == 34 && a == 2) {
            final low = r[b].toUnsigned(32);
            r[d] =
                (((low & BigInt.from(0x00ff00ff)) << 8) |
                        ((low & BigInt.from(0xff00ff00)) >> 8))
                    .toSigned(32) &
                _mask64;
          } else {
            (decoded.putIfAbsent(word, () => V5HashBitField.decode(word))
                    as V5HashBitField)
                .apply(r);
          }
        } else if (operation == 17) {
          final sub = (word >> 6) & 63;
          if (sub == 50 || sub == 30) {
            if (sub == 50) r[b] = BigInt.from(pc + 4);
            final target = _address(r[c]);
            if (target == _stop) break;
            if (target == _bridge) {
              intrinsic(_address(r[4]) - _base, _address(r[5]));
            } else {
              next = target;
            }
          } else if (sub == 13) {
            // Native memory barrier. A private single-thread machine has no shared memory.
          } else if (sub == 57) {
            final product = r[a].toUnsigned(32) * r[c].toUnsigned(32);
            high = (product >> 32).toSigned(32) & _mask64;
          } else if (sub == 52) {
            r[b] = high;
          } else {
            applyV5HashArithmetic(
              operation: sub,
              a: a,
              b: b,
              c: c,
              d: d,
              registers: r,
            );
          }
        } else {
          throw FormatException(
            'Unverified F13 opcode $operation at 0x${(pc - _base).toRadixString(16)}',
          );
        }
        pc = next;
      }
    } finally {
      depth--;
    }
  }

  void intrinsic(int wrapper, int frame) {
    final fn = memory.integer(frame), target = fn - _base;
    int q(int index) => memory.integer(frame + index * 8);
    final List<int> args;
    int? destination;
    var width = 0;
    switch (wrapper) {
      case 0x2abe18 ||
          0x2abe54 ||
          0x2ac074 ||
          0x2ac09c ||
          0x2ac0c4 ||
          0x2ac0ec ||
          0x2ac114:
        args = [q(1), q(2), q(3)];
      case 0x2abe2c:
        args = [
          q(1),
          memory.integer(frame + 16, 1),
          memory.integer(frame + 20, 4),
        ];
      case 0x2abe40 || 0x2ac060 || 0x2ac088 || 0x2ac0b0 || 0x2ac0d8 || 0x2ac100:
        args = [q(1), memory.integer(frame + 16, 1), q(3)];
      case 0x2abe68:
        args = [q(1), q(2), q(3), q(4)];
        destination = frame + 40;
        width = 8;
      case 0x2abe9c:
        args = [q(1), q(2), q(3)];
        destination = frame + 32;
        width = 8;
      case 0x2abebc:
        args = [q(1), memory.integer(frame + 16, 4), q(3), q(4)];
        destination = frame + 40;
        width = 8;
      case 0x2abe8c ||
          0x2abee0 ||
          0x2abef0 ||
          0x2abf00 ||
          0x2abf10 ||
          0x2abf20 ||
          0x2abfc4:
        args = [q(1), q(2)];
      case 0x2abf30:
        args = [];
        destination = frame + 8;
        width = 4;
      case 0x2abf4c || 0x2abff4:
        args = [q(1)];
      case 0x2abfd4:
        args = [q(1), q(2)];
        destination = frame + 24;
        width = 4;
      default:
        throw FormatException(
          'Unverified F13 call adapter 0x${wrapper.toRadixString(16)}',
        );
    }
    var result = 0;
    final name = sdk.imports[fn];
    if (name == 'memcpy' || name == '__memcpy_chk' || target == 0x3a0840) {
      memory.write(args[0], memory.read(args[1], args[2]));
      result = args[0];
    } else if (name == 'memset' || name == '__memset_chk') {
      if (args[2] < 0 || args[2] > 65536) {
        throw const FormatException('F13 fill budget');
      }
      memory.write(args[0], List.filled(args[2], args[1] & 255));
      result = args[0];
    } else if (target == 0x17d5a4) {
      var complete = false;
      for (var i = 0; i < 4096; i++) {
        final mask = memory.integer(args[2] + i, 1);
        if (mask == 0) {
          complete = true;
          break;
        }
        memory.putInt(args[1] + i, memory.integer(args[0] + i, 1) ^ mask, 1);
      }
      if (!complete) throw const FormatException('F13 literal limit');
    } else if (target == 0x26f2e8) {
      if (args[2] < 0 || args[2] > 65535) {
        throw const FormatException('F13 buffer limit');
      }
      memory.byteArray(args[0], List.filled(args[2], args[1] & 255));
    } else if (target == 0x26f3b8) {
      memory.byteArray(args[0], memory.cString(args[1]));
    } else if (target == 0x26f52c) {
      memory.putInt(args[0] + 16, 0);
      memory.put(args[0] + 8, _mask64);
    } else if (target == 0x223fdc || target == 0x22438c) {
      // Baseline virtual context results in all six native traces. Separate
      // return-value perturbations confirmed these paths do not alter F13.
      result = target == 0x223fdc ? 1 : 0;
    } else if (target == 0x298054) {
      memory.putInt(args[0], environment);
      memory.putInt(args[0] + 8, 0);
    } else if (target == 0x27db30) {
      final key = String.fromCharCodes(
        memory.cString(memory.integer(args[1] + 16)),
      );
      result = flags[key] ?? 694367;
    } else if (const {
      0x2ab038,
      0x2ab280,
      0x2ab4c8,
      0x2ab710,
      0x2ab958,
      0x2abba0,
    }.contains(target)) {
      crcTables(target, args[0]);
    } else {
      throw FormatException(
        'Unverified F13 intrinsic 0x${target.toRadixString(16)} via 0x${wrapper.toRadixString(16)}',
      );
    }
    if (destination != null) memory.putInt(destination, result, width);
  }

  void crcTables(int target, int once) {
    const configurations = {
      0x2ab038: (0x4628b8, 0xedda0, 0xee450, 0x3d6c40, 0x3d6c60),
      0x2ab280: (0x462900, 0xee840, 0xeeef0, 0x3d6c70, 0x3d6c90),
      0x2ab4c8: (0x462948, 0xef2e0, 0xef990, 0x3d6ca0, 0x3d6cc0),
      0x2ab710: (0x462990, 0xefd80, 0xf0400, 0x3d6cd0, 0x3d6cf0),
      0x2ab958: (0x4629d8, 0xf07f0, 0xf0ea0, 0x3d6d00, 0x3d6d20),
      0x2abba0: (0x462a20, 0xf1290, 0xf1940, 0x3d6d30, 0x3d6d50),
    };
    final config = configurations[target]!;
    if (once != _base + config.$1 + 64) {
      throw const FormatException('Invalid F13 table guard');
    }
    if (memory.get(once) == _mask64) return;
    final table = memory.alloc(16384);
    for (var i = 0; i < 8; i++) {
      memory.putInt(_base + config.$1 + i * 8, table + i * 2048);
    }
    final cached = tables[target];
    if (cached != null) {
      memory.write(table, cached);
    } else {
      run(config.$2, memory.arguments([table, 0]), config.$4, config.$5);
      for (var i = 0; i < 7; i++) {
        run(
          config.$3,
          memory.arguments([table + i * 2048, table + (i + 1) * 2048]),
          0,
          0,
        );
      }
      tables[target] = memory.read(table, 16384);
    }
    memory.put(once, _mask64);
  }
}
