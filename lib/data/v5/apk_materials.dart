// SPDX-License-Identifier: GPL-3.0-only
// APK pins were measured from the authorized official 7.4.3.32 phone APK.
// ZIP layout: https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT
// No APK, native SDK, or license payload is distributed with this source.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

enum ApkMaterial { nativeLibrary, sdkDex, bootstrapDex }

class ApkEntryPin {
  const ApkEntryPin(this.name, this.size, this.sha256);
  final String name;
  final int size;
  final String sha256;
}

class OfficialApkProfile {
  const OfficialApkProfile({
    required this.versionName,
    required this.size,
    required this.sha256,
    required this.entries,
  });

  final String versionName;
  final int size;
  final String sha256;
  final Map<ApkMaterial, ApkEntryPin> entries;

  /// Alternate official container. Native SDK and license bytes were verified
  /// identical to 7.4.3.32; DEX containers/locations are version-specific.
  static const hongguo74132 = OfficialApkProfile(
    versionName: '7.4.1.32',
    size: 149926819,
    sha256: 'fa74c53b6d6a0c7b79eedadadbad98a7f50c16d86827d70d9ed94ee7d3437077',
    entries: {
      ApkMaterial.nativeLibrary: ApkEntryPin(
        'lib/arm64-v8a/libmetasec_ml.so',
        4501136,
        'c6831ab265a0cb76dacfa3b7041e9ea0f706490106a74e12f39058671cc14fe3',
      ),
      ApkMaterial.sdkDex: ApkEntryPin(
        'classes22.dex',
        13047472,
        '8b1c5f8e4fa0a67f3bbec3ba716217068c6ea8693b34dc42f87192469b2a0da4',
      ),
      ApkMaterial.bootstrapDex: ApkEntryPin(
        'classes25.dex',
        11361016,
        'e556b98ae9f13cadf9c032277d09f1e01746f34633e7f2038a922895beee9a60',
      ),
    },
  );

  static const hongguo74332 = OfficialApkProfile(
    versionName: '7.4.3.32',
    size: 153286579,
    sha256: 'd5dfc064cad03d85f555cc98f3803922055b1eb7339b1f3bc783918199fa3b9d',
    entries: {
      ApkMaterial.nativeLibrary: ApkEntryPin(
        'lib/arm64-v8a/libmetasec_ml.so',
        4501136,
        'c6831ab265a0cb76dacfa3b7041e9ea0f706490106a74e12f39058671cc14fe3',
      ),
      ApkMaterial.sdkDex: ApkEntryPin(
        'classes23.dex',
        13044540,
        '8b3d4262dd6529e8e8551178680528f191760e4971f3b712ebe34c5aae2203de',
      ),
      ApkMaterial.bootstrapDex: ApkEntryPin(
        'classes26.dex',
        10417728,
        'b917a21b08c6606ae5141d47abb2f43a9170264b5c9311d229a3c75e8544f001',
      ),
    },
  );
}

/// A future HTTPS provider must use a verified official object URL and enforce
/// 206, exact Content-Range/total size, response limits, and TLS. No network
/// provider is supplied here. The store additionally pins every output's hash.
abstract interface class ApkRangeSource {
  int get length;
  Future<Uint8List> readRange(int offset, int length);
}

/// Imports pinned APK materials. It neither downloads nor executes code.
/// [cacheDirectory] must be private application support storage,
/// outside source/build/package directories. Import is an explicit caller action.
class ApkMaterialStore {
  ApkMaterialStore({
    required this.cacheDirectory,
    this.profile = OfficialApkProfile.hongguo74332,
  }) {
    if (!_isDigest(profile.sha256) ||
        profile.size <= 0 ||
        profile.entries.length != ApkMaterial.values.length ||
        profile.entries.values.any(
          (pin) =>
              !_isDigest(pin.sha256) ||
              pin.size <= 0 ||
              pin.size > 32 * 1024 * 1024,
        )) {
      throw ArgumentError('Invalid APK material profile');
    }
  }

  final Directory cacheDirectory;
  final OfficialApkProfile profile;
  Directory get _destination =>
      Directory(p.join(cacheDirectory.path, profile.sha256));

  /// Returns null only if this version has never been imported. Corrupt or
  /// incomplete caches fail explicitly instead of silently trusting stale data.
  Future<VerifiedApkMaterials?> open() async {
    final type = await FileSystemEntity.type(
      _destination.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.directory) {
      throw const FormatException('Invalid APK material cache');
    }
    final materials = VerifiedApkMaterials._(_destination, profile);
    for (final kind in ApkMaterial.values) {
      await materials.read(kind);
    }
    return materials;
  }

  Future<VerifiedApkMaterials> importApk(File apk) async {
    if (await apk.length() != profile.size ||
        (await sha256.bind(apk.openRead()).first).toString() !=
            profile.sha256) {
      throw const FormatException('APK version or integrity mismatch');
    }
    return _import(() => _PinnedZip.open(apk));
  }

  /// Imports only the directory and selected entries from an exact range
  /// provider. This verifies the selected entry hashes, NOT the full APK hash.
  /// The caller retains ownership of the source and must close its transport.
  Future<VerifiedApkMaterials> importRanges(ApkRangeSource source) async {
    if (source.length != profile.size) {
      throw const FormatException('APK range source size mismatch');
    }
    return _import(() => _PinnedZip.openRanges(source));
  }

  Future<VerifiedApkMaterials> _import(
    Future<_PinnedZip> Function() openZip,
  ) async {
    final existing = await open();
    if (existing != null) return existing;
    await cacheDirectory.create(recursive: true);
    Directory? stage;
    _PinnedZip? reader;
    try {
      reader = await openZip();
      stage = await cacheDirectory.createTemp('apk-import-');
      for (final kind in ApkMaterial.values) {
        final bytes = await reader.extract(profile.entries[kind]!);
        await File(
          p.join(stage.path, '${kind.name}.bin'),
        ).writeAsBytes(bytes, flush: true);
      }
      // Directory rename publishes a complete cache, never partial files. If a
      // concurrent importer won, validate its complete result before using it.
      try {
        await stage.rename(_destination.path);
      } on FileSystemException {
        final concurrent = await open();
        if (concurrent != null) return concurrent;
        rethrow;
      }
      return (await open())!;
    } finally {
      await reader?.close();
      if (stage != null && await stage.exists()) {
        await stage.delete(recursive: true);
      }
    }
  }
}

class VerifiedApkMaterials {
  VerifiedApkMaterials._(this._directory, this.profile);
  final Directory _directory;
  final OfficialApkProfile profile;

  /// Revalidates on every read: possession of this object is not permission to
  /// trust bytes that may have changed on disk after import.
  Future<Uint8List> read(ApkMaterial kind) async {
    final file = File(p.join(_directory.path, '${kind.name}.bin'));
    final pin = profile.entries[kind]!;
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() != pin.size) {
      throw const FormatException('Missing or invalid APK material');
    }
    final bytes = await file.readAsBytes();
    _verify(bytes, pin);
    return bytes;
  }

  Future<Uint8List> readNativeLibrary() => read(ApkMaterial.nativeLibrary);
  Future<Uint8List> readSdkDex() => read(ApkMaterial.sdkDex);
  Future<Uint8List> readBootstrapDex() => read(ApkMaterial.bootstrapDex);

  @override
  String toString() => 'VerifiedApkMaterials(${profile.versionName})';
}

bool _isDigest(String value) => RegExp(r'^[0-9a-f]{64}$').hasMatch(value);

void _verify(Uint8List bytes, ApkEntryPin pin) {
  if (bytes.length != pin.size ||
      sha256.convert(bytes).toString() != pin.sha256) {
    throw const FormatException('APK material integrity mismatch');
  }
}

class _ZipEntry {
  const _ZipEntry(
    this.name,
    this.flags,
    this.method,
    this.crc,
    this.compressed,
    this.size,
    this.offset,
  );
  final String name;
  final int flags, method, crc, compressed, size, offset;
}

/// Deliberately restricted to single-disk, non-ZIP64 APK archives. Names from
/// the ZIP are never used as destination paths. Decompression has a hard cap.
class _PinnedZip {
  _PinnedZip(this.source, this.entries, this.directoryOffset);
  final ApkRangeSource source;
  RandomAccessFile? _localFile;
  final Map<String, _ZipEntry> entries;
  final int directoryOffset;

  static Future<_PinnedZip> open(File source) async {
    final file = await source.open();
    try {
      final result = await openRanges(
        _FileRangeSource(file, await file.length()),
      );
      result._localFile = file;
      return result;
    } catch (_) {
      await file.close();
      rethrow;
    }
  }

  static Future<_PinnedZip> openRanges(ApkRangeSource source) async {
    final length = source.length;
    if (length < 22) throw const FormatException('Truncated APK ZIP');
    final tailSize = length < 65557 ? length : 65557;
    final tail = await _read(source, length - tailSize, tailSize);
    var end = -1;
    for (var at = tail.length - 22; at >= 0; at--) {
      if (_u32(tail, at) == 0x06054b50 &&
          at + 22 + _u16(tail, at + 20) == tail.length) {
        end = at;
        break;
      }
    }
    if (end < 0) throw const FormatException('Missing APK ZIP directory');
    final count = _u16(tail, end + 10);
    final size = _u32(tail, end + 12);
    final offset = _u32(tail, end + 16);
    if (_u16(tail, end + 4) != 0 ||
        _u16(tail, end + 6) != 0 ||
        _u16(tail, end + 8) != count ||
        count == 0xffff ||
        size > 8 * 1024 * 1024 ||
        offset + size != length - tailSize + end) {
      throw const FormatException('Unsupported APK ZIP directory');
    }
    final directory = await _read(source, offset, size);
    final entries = <String, _ZipEntry>{};
    var at = 0;
    for (var index = 0; index < count; index++) {
      if (at + 46 > size || _u32(directory, at) != 0x02014b50) {
        throw const FormatException('Invalid APK ZIP directory entry');
      }
      final nameLength = _u16(directory, at + 28);
      final next =
          at +
          46 +
          nameLength +
          _u16(directory, at + 30) +
          _u16(directory, at + 32);
      if (next > size || _u16(directory, at + 34) != 0) {
        throw const FormatException('Invalid APK ZIP entry bounds');
      }
      // The official APK's material names are ASCII, independent of bit 11.
      final name = utf8.decode(
        directory.sublist(at + 46, at + 46 + nameLength),
      );
      if (entries.containsKey(name)) {
        throw const FormatException('Duplicate APK ZIP entry');
      }
      entries[name] = _ZipEntry(
        name,
        _u16(directory, at + 8),
        _u16(directory, at + 10),
        _u32(directory, at + 16),
        _u32(directory, at + 20),
        _u32(directory, at + 24),
        _u32(directory, at + 42),
      );
      at = next;
    }
    if (at != size) {
      throw const FormatException('Unexpected APK directory data');
    }
    return _PinnedZip(source, entries, offset);
  }

  Future<Uint8List> extract(ApkEntryPin pin) async {
    final entry = entries[pin.name];
    if (entry == null ||
        entry.size != pin.size ||
        entry.compressed > 32 * 1024 * 1024 ||
        entry.flags & 0x2041 != 0 ||
        (entry.method != 0 && entry.method != 8) ||
        entry.offset + 30 > directoryOffset) {
      throw const FormatException('Unsupported or missing APK material');
    }
    final local = await _read(source, entry.offset, 30);
    if (_u32(local, 0) != 0x04034b50 ||
        _u16(local, 6) != entry.flags ||
        _u16(local, 8) != entry.method) {
      throw const FormatException('APK ZIP local header mismatch');
    }
    final nameLength = _u16(local, 26);
    final start = entry.offset + 30 + nameLength + _u16(local, 28);
    if (start + entry.compressed > directoryOffset ||
        utf8.decode(await _read(source, entry.offset + 30, nameLength)) !=
            entry.name ||
        (entry.flags & 8 == 0 &&
            (_u32(local, 14) != entry.crc ||
                _u32(local, 18) != entry.compressed ||
                _u32(local, 22) != entry.size))) {
      throw const FormatException('APK ZIP material bounds mismatch');
    }
    final compressed = await _read(source, start, entry.compressed);
    final Uint8List bytes;
    if (entry.method == 0) {
      bytes = compressed;
    } else {
      final sink = _BoundedSink(pin.size);
      final decoder = ZLibDecoder(raw: true).startChunkedConversion(sink);
      // Feed in chunks so oversized output is rejected without allocating the
      // whole inflated stream first, even for a malformed custom profile.
      for (var at = 0; at < compressed.length; at += 4096) {
        final end = at + 4096 < compressed.length
            ? at + 4096
            : compressed.length;
        decoder.add(Uint8List.sublistView(compressed, at, end));
      }
      decoder.close();
      bytes = sink.bytes.takeBytes();
    }
    _verify(bytes, pin);
    return bytes;
  }

  Future<void> close() async => _localFile?.close();
}

class _FileRangeSource implements ApkRangeSource {
  _FileRangeSource(this.file, this.length);
  final RandomAccessFile file;
  @override
  final int length;
  @override
  Future<Uint8List> readRange(int offset, int length) async {
    await file.setPosition(offset);
    return file.read(length);
  }
}

class _BoundedSink implements Sink<List<int>> {
  _BoundedSink(this.limit);
  final int limit;
  final bytes = BytesBuilder(copy: false);
  @override
  void add(List<int> data) {
    if (bytes.length + data.length > limit) {
      throw const FormatException('APK material decompression limit');
    }
    bytes.add(data);
  }

  @override
  void close() {}
}

Future<Uint8List> _read(ApkRangeSource source, int offset, int length) async {
  if (offset < 0 ||
      length < 0 ||
      length > 32 * 1024 * 1024 ||
      offset + length > source.length) {
    throw const FormatException('Invalid APK ZIP range');
  }
  final bytes = await source.readRange(offset, length);
  if (bytes.length != length) {
    throw const FormatException('Truncated APK ZIP data');
  }
  return bytes;
}

int _u16(Uint8List bytes, int at) =>
    ByteData.sublistView(bytes).getUint16(at, Endian.little);
int _u32(Uint8List bytes, int at) =>
    ByteData.sublistView(bytes).getUint32(at, Endian.little);
