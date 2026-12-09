import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/apk_materials.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  setUp(() async {
    final parent = Directory(
      Platform.environment['HONGGUO_TEST_TEMP'] ??
          p.join(Directory.current.path, 'build', 'v5-material-tests'),
    );
    await parent.create(recursive: true);
    root = await parent.createTemp('case-');
  });
  tearDown(() async => root.delete(recursive: true));

  for (final compressed in [false, true]) {
    test(
      'imports ${compressed ? 'deflated' : 'stored'} pinned entries and reopens offline',
      () async {
        final fixture = _Fixture(compressed: compressed);
        final apk = await File(
          p.join(root.path, 'local.apk'),
        ).writeAsBytes(fixture.zip);
        final cache = Directory(p.join(root.path, 'cache'));
        final store = ApkMaterialStore(
          cacheDirectory: cache,
          profile: fixture.profile,
        );
        expect(await store.open(), isNull);
        final materials = await store.importApk(apk);
        expect(
          await materials.readNativeLibrary(),
          fixture.data['lib/arm64-v8a/sdk.so'],
        );
        expect(
          await materials.readBootstrapDex(),
          fixture.data['bootstrap.dex'],
        );
        await apk.delete();
        final reopened = await ApkMaterialStore(
          cacheDirectory: cache,
          profile: fixture.profile,
        ).open();
        expect(await reopened!.readSdkDex(), fixture.data['sdk.dex']);
        // Unselected paths, including hostile ZIP names, are never written.
        final cachedFiles = await cache
            .list(recursive: true)
            .where((e) => e is File)
            .toList();
        expect(cachedFiles.length, 3);
        expect(await File(p.join(root.path, 'escape.txt')).exists(), false);
      },
    );
  }

  test(
    'wrong complete APK digest is rejected without creating cache',
    () async {
      final fixture = _Fixture();
      final bytes = Uint8List.fromList(fixture.zip)..[0] ^= 1;
      final apk = await File(
        p.join(root.path, 'local.apk'),
      ).writeAsBytes(bytes);
      final cache = Directory(p.join(root.path, 'cache'));
      final store = ApkMaterialStore(
        cacheDirectory: cache,
        profile: fixture.profile,
      );
      await expectLater(store.importApk(apk), throwsFormatException);
      expect(await cache.exists(), false);
    },
  );

  test(
    'range import requests only directory and selected entry bytes',
    () async {
      final fixture = _Fixture(padded: true);
      final source = _MemoryRanges(fixture.zip);
      final store = ApkMaterialStore(
        cacheDirectory: Directory(p.join(root.path, 'cache')),
        profile: fixture.profile,
      );
      final materials = await store.importRanges(source);
      expect(
        await materials.readNativeLibrary(),
        fixture.data['lib/arm64-v8a/sdk.so'],
      );
      expect(source.requested, lessThan(fixture.zip.length ~/ 2));
      expect(source.largest, lessThanOrEqualTo(65557));
    },
  );

  test('range import rejects short reads', () async {
    final fixture = _Fixture();
    final store = ApkMaterialStore(
      cacheDirectory: Directory(p.join(root.path, 'cache')),
      profile: fixture.profile,
    );
    await expectLater(
      store.importRanges(_MemoryRanges(fixture.zip, shortRead: true)),
      throwsFormatException,
    );
    expect(await store.open(), isNull);
  });

  test(
    'entry hash mismatch and duplicate names never publish a cache',
    () async {
      for (final duplicate in [false, true]) {
        final fixture = _Fixture(
          duplicate: duplicate,
          badEntryHash: !duplicate,
        );
        final apk = await File(
          p.join(root.path, 'local.apk'),
        ).writeAsBytes(fixture.zip);
        final cache = Directory(p.join(root.path, 'cache-$duplicate'));
        final store = ApkMaterialStore(
          cacheDirectory: cache,
          profile: fixture.profile,
        );
        await expectLater(store.importApk(apk), throwsFormatException);
        expect(await store.open(), isNull);
        expect(await cache.list().toList(), isEmpty);
      }
    },
  );

  test(
    'cached bytes are revalidated both on reopen and on existing handles',
    () async {
      final fixture = _Fixture();
      final apk = await File(
        p.join(root.path, 'local.apk'),
      ).writeAsBytes(fixture.zip);
      final cache = Directory(p.join(root.path, 'cache'));
      final store = ApkMaterialStore(
        cacheDirectory: cache,
        profile: fixture.profile,
      );
      final materials = await store.importApk(apk);
      final file = File(
        p.join(cache.path, fixture.profile.sha256, 'nativeLibrary.bin'),
      );
      final changed = await file.readAsBytes();
      changed[0] ^= 1;
      await file.writeAsBytes(changed);
      await expectLater(materials.readNativeLibrary(), throwsFormatException);
      await expectLater(store.open(), throwsFormatException);
    },
  );

  test('decompression larger than pinned size is rejected', () async {
    final fixture = _Fixture(compressed: true, truncatedSize: true);
    final apk = await File(
      p.join(root.path, 'local.apk'),
    ).writeAsBytes(fixture.zip);
    final store = ApkMaterialStore(
      cacheDirectory: Directory(p.join(root.path, 'cache')),
      profile: fixture.profile,
    );
    await expectLater(store.importApk(apk), throwsFormatException);
    expect(await store.open(), isNull);
  });

  final officialPath = Platform.environment['HONGGUO_OFFICIAL_APK'];
  test(
    'explicit local official APK import and offline verification',
    () async {
      final store = ApkMaterialStore(
        cacheDirectory: Directory(p.join(root.path, 'official-cache')),
      );
      final materials = await store.importApk(File(officialPath!));
      expect((await materials.readNativeLibrary()).sublist(0, 4), [
        0x7f,
        0x45,
        0x4c,
        0x46,
      ]);
      expect(await store.open(), isNotNull);
    },
    skip: officialPath == null
        ? 'Set HONGGUO_OFFICIAL_APK to a locally verified APK; no material fixtures are bundled.'
        : false,
  );
}

class _Fixture {
  _Fixture({
    bool compressed = false,
    bool duplicate = false,
    bool badEntryHash = false,
    bool truncatedSize = false,
    bool padded = false,
  }) {
    if (padded) data['padding.bin'] = List<int>.filled(200000, 7);
    final items = data.entries.map((e) => MapEntry(e.key, e.value)).toList();
    if (duplicate) items.add(items.first);
    zip = _zip(items, compressed: compressed, truncatedSize: truncatedSize);
    final pins = <ApkMaterial, ApkEntryPin>{};
    for (var i = 0; i < 3; i++) {
      final item = items[i];
      pins[ApkMaterial.values[i]] = ApkEntryPin(
        item.key,
        item.value.length - (truncatedSize ? 1 : 0),
        badEntryHash ? '0' * 64 : sha256.convert(item.value).toString(),
      );
    }
    profile = OfficialApkProfile(
      versionName: 'synthetic-test-only',
      size: zip.length,
      sha256: sha256.convert(zip).toString(),
      entries: pins,
    );
  }
  final data = <String, List<int>>{
    'lib/arm64-v8a/sdk.so': List.generate(10000, (i) => i & 255),
    'sdk.dex': utf8.encode('synthetic SDK data'),
    'bootstrap.dex': utf8.encode('synthetic application data'),
    '../../escape.txt': utf8.encode('must never be extracted'),
  };
  late final Uint8List zip;
  late final OfficialApkProfile profile;
}

class _MemoryRanges implements ApkRangeSource {
  _MemoryRanges(this.bytes, {this.shortRead = false});
  final Uint8List bytes;
  final bool shortRead;
  int requested = 0, largest = 0;
  @override
  int get length => bytes.length;
  @override
  Future<Uint8List> readRange(int offset, int length) async {
    requested += length;
    if (length > largest) largest = length;
    return Uint8List.sublistView(
      bytes,
      offset,
      offset + length - (shortRead ? 1 : 0),
    );
  }
}

// Synthetic ZIP fixtures contain no official bytes. This writer follows the
// public record layout independently; test hashes cover all extracted bytes.
Uint8List _zip(
  List<MapEntry<String, List<int>>> entries, {
  required bool compressed,
  required bool truncatedSize,
}) {
  final output = BytesBuilder(), directory = BytesBuilder();
  for (final entry in entries) {
    final name = utf8.encode(entry.key);
    final payload = compressed
        ? ZLibEncoder(raw: true).convert(entry.value)
        : entry.value;
    final size = entry.value.length - (truncatedSize ? 1 : 0);
    final crc = _crc32(entry.value);
    final local = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(8, compressed ? 8 : 0, Endian.little)
      ..setUint32(14, crc, Endian.little)
      ..setUint32(18, payload.length, Endian.little)
      ..setUint32(22, size, Endian.little)
      ..setUint16(26, name.length, Endian.little);
    final central = ByteData(46)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 20, Endian.little)
      ..setUint16(10, compressed ? 8 : 0, Endian.little)
      ..setUint32(16, crc, Endian.little)
      ..setUint32(20, payload.length, Endian.little)
      ..setUint32(24, size, Endian.little)
      ..setUint16(28, name.length, Endian.little)
      ..setUint32(42, output.length, Endian.little);
    output.add(local.buffer.asUint8List());
    output.add(name);
    output.add(payload);
    directory.add(central.buffer.asUint8List());
    directory.add(name);
  }
  final end = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, entries.length, Endian.little)
    ..setUint16(10, entries.length, Endian.little)
    ..setUint32(12, directory.length, Endian.little)
    ..setUint32(16, output.length, Endian.little);
  output.add(directory.takeBytes());
  output.add(end.buffer.asUint8List());
  return output.takeBytes();
}

int _crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xedb88320 : 0);
    }
  }
  return crc ^ 0xffffffff;
}
