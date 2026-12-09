// SPDX-License-Identifier: GPL-3.0-only
// Field types/defaults independently recovered from official descriptors
// 0x3d1490/0x3d1378 and constructor 0x28f598. Known mappings were checked against
// the official SDI request and its own query; captured values are never inputs.
import 'dart:typed_data';

import 'wire.dart';

/// A minimally collected SDK request with explicit, caller-owned source data.
/// Uncollected fields use verified native defaults, not invented phone values.
class SdiRequestPayload {
  SdiRequestPayload({
    required Map<String, String> profile,
    required this.deviceId,
    this.previousTicket = '',
  }) : profile = Map.unmodifiable(profile) {
    if (!RegExp(r'^[1-9]\d{15,19}$').hasMatch(deviceId) ||
        profile['aid'] != '8662' ||
        profile['device_platform'] != 'android' ||
        previousTicket.length > 4096 ||
        previousTicket.contains('\u0000')) {
      throw ArgumentError('Invalid SDI request identity or profile');
    }
    for (final name in [
      'aid',
      'version_name',
      'device_brand',
      'device_type',
      'os_version',
      'resolution',
      'dpi',
      'rom_version',
      'os_api',
    ]) {
      final value = profile[name];
      if (value == null ||
          value.isEmpty ||
          value.length > 2048 ||
          value.contains('\u0000')) {
        throw ArgumentError('Missing or invalid SDI profile field: $name');
      }
    }
    if (int.tryParse(profile['dpi']!) case final int dpi
        when dpi > 0 && dpi < 10000) {
      // Checked numeric profile data, not inferred hardware values.
    } else {
      throw ArgumentError('Invalid SDI display density');
    }
    if (int.tryParse(profile['os_api']!) case final int api
        when api > 0 && api < 1000) {
      // Checked numeric profile data.
    } else {
      throw ArgumentError('Invalid SDI OS API level');
    }
  }

  static const sdkVersion = 'v04.10.03-ml-android';
  static const sdkVersionCode = 67764992;
  static const unsetText = '!notset!';
  static const unsetNumber = -999999;
  final Map<String, String> profile;
  final String deviceId, previousTicket;

  Uint8List encode() {
    final environment = _encodeEnvironment();
    final writer = WireWriter()..bytes(1, environment);
    final text = <int, String>{
      2: previousTicket, 3: 'android', 4: sdkVersion, 6: profile['aid']!,
      7: profile['version_name']!, 8: deviceId,
      // Their native getter sources are still being established. Retain the
      // proven pre-collection defaults rather than aliasing unrelated IDs.
      9: unsetText,
      12: unsetText,
      13: unsetText,
      14: unsetText,
      15: unsetText,
      17: unsetText,
    };
    final numbers = <int, int>{
      5: sdkVersionCode,
      10: unsetNumber,
      11: unsetNumber,
      16: unsetNumber,
    };
    for (var field = 2; field <= 17; field++) {
      final value = text[field];
      if (value != null) {
        // The native string setter clears a null/empty previous ticket.
        if (value.isNotEmpty) writer.string(field, value);
      } else if (numbers.containsKey(field)) {
        writer.signed(field, BigInt.from(numbers[field]!));
      }
    }
    return writer.finish();
  }

  Uint8List _encodeEnvironment() {
    const strings = <int>{
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      9,
      11,
      12,
      19,
      20,
      21,
      22,
      23,
      24,
      26,
      28,
      31,
      32,
      33,
      34,
      35,
      38,
      39,
      40,
      44,
      47,
      50,
      53,
      54,
      55,
      93,
      94,
      95,
      96,
      109,
      110,
      111,
      115,
      121,
      124,
      126,
      127,
      128,
      129,
      130,
      134,
      135,
      2000,
      2001,
    };
    const numbers = <int>{
      8,
      10,
      13,
      14,
      15,
      16,
      17,
      18,
      25,
      27,
      29,
      30,
      36,
      37,
      41,
      42,
      43,
      45,
      46,
      48,
      49,
      51,
      52,
      56,
      57,
      58,
      59,
      60,
      61,
      62,
      63,
      64,
      65,
      66,
      67,
      68,
      69,
      70,
      71,
      72,
      73,
      74,
      75,
      76,
      77,
      78,
      79,
      80,
      81,
      82,
      83,
      84,
      85,
      86,
      87,
      88,
      90,
      91,
      92,
      97,
      98,
      99,
      100,
      101,
      102,
      103,
      104,
      105,
      106,
      112,
      113,
      114,
      116,
      117,
      119,
      120,
      122,
      125,
      131,
      132,
      133,
    };
    final values = <int, String>{
      2: profile['device_brand']!,
      3: profile['device_type']!,
      5: 'Android',
      6: profile['os_version']!,
      7: profile['resolution']!,
      9: profile['rom_version']!,
    };
    final scalars = <int, int>{
      8: int.parse(profile['dpi']!),
      48: int.parse(profile['os_api']!),
    };
    // The constructor seeds these repeated fields with one sentinel element.
    const repeatedText = 89;
    const repeatedSigned = {118, 123};
    const repeatedInt64 = {107, 108};
    final fields = <int>{
      ...strings,
      ...numbers,
      repeatedText,
      ...repeatedSigned,
      ...repeatedInt64,
    }.toList()..sort();
    final writer = WireWriter();
    for (final field in fields) {
      if (strings.contains(field) || field == repeatedText) {
        writer.string(field, values[field] ?? unsetText);
      } else if (repeatedInt64.contains(field)) {
        writer.uint(field, (BigInt.one << 64) + BigInt.from(unsetNumber));
      } else {
        writer.signed(field, BigInt.from(scalars[field] ?? unsetNumber));
      }
    }
    return writer.finish();
  }

  @override
  String toString() => 'SdiRequestPayload([identity and ticket redacted])';
}
