import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hongguo_studio/data/v5/default_materials.dart';
import 'package:hongguo_studio/data/v5/installation.dart';
import 'package:hongguo_studio/data/v5/sdk_exchange.dart';
import 'package:hongguo_studio/data/v5/sdk_license.dart';
import 'package:hongguo_studio/data/v5/sdi_payload.dart';
import 'package:hongguo_studio/data/v5/sdi_session.dart';
import 'package:hongguo_studio/data/v5/sdi_session_coordinator.dart';
import 'package:hongguo_studio/data/v5/source_profile.dart';

class _EphemeralStore implements SdiSessionStore {
  final _values = <String, SdiSession>{};
  @override
  Future<SdiSession?> read(String binding) async => _values[binding];
  @override
  Future<void> write(SdiSession value) async {
    _values[value.installationBinding] = value;
  }

  @override
  Future<void> delete(String binding) async {
    _values.remove(binding);
  }
}

void main() {
  final enabled = Platform.environment['HONGGUO_V5_SDI_LIVE'] == '1';
  final identityPath = Platform.environment['HONGGUO_V5_LIVE_INSTALLATION'];
  final cachePath = Platform.environment['HONGGUO_V5_MATERIAL_CACHE'];
  test(
    'one SDI exchange for this program own installation, metadata only',
    () async {
      final installation = V5Installation.fromJson(
        jsonDecode(await File(identityPath!).readAsString())
            as Map<String, dynamic>,
      );
      // Require an existing verified cache; this test does not fetch more material.
      final offline = MockClient(
        (_) async => throw StateError('Verified material cache required'),
      );
      addTearDown(offline.close);
      final materials = await loadDefaultV5Materials(
        cacheDirectory: Directory(cachePath!),
        client: offline,
      );
      final license = (await SdkLicense.read(materials)).decodeForApp('8662');
      final client = http.Client();
      addTearDown(client.close);
      final coordinator = SdiSessionCoordinator(
        exchange: SdkExchange(
          client: client,
          codec: SdiType2Codec(
            commonKey: license.requireKeyMaterial('common_key', length: 32),
          ),
          licenseId: license.licenseId,
          profile: V5SourceProfile.desktop.query,
          headersForRequest: (_) async => {'lc': '101'},
        ),
        sdkMaterialVersion: materials.profile.sha256,
        // Test tickets remain in memory and never enter repository artifacts.
        store: _EphemeralStore(),
      );
      final result = await coordinator.prepare(
        deviceId: installation.visitor.deviceId,
        installId: installation.visitor.installId,
        cdid: installation.cdid,
      );
      expect([200, 202].contains(result.statusCode), isTrue);
      expect(result.ticket.isNotEmpty, isTrue);
      // This deliberately excludes IDs, cookies, request bytes and ticket text.
      // ignore: avoid_print
      print(
        jsonEncode({
          'status': result.statusCode,
          'ticket_length': result.ticket.length,
        }),
      );
    },
    skip: !enabled || identityPath == null || cachePath == null
        ? 'Requires explicit HONGGUO_V5_SDI_LIVE=1 and private own-installation/material-cache paths.'
        : false,
    timeout: const Timeout(Duration(seconds: 65)),
  );
}
