import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:hongguo_studio/data/v5/default_materials.dart';
import 'package:hongguo_studio/data/v5/sdk_license.dart';

void main() {
  final path = Platform.environment['HONGGUO_V5_MATERIAL_CACHE'];
  test('official direct CDN range import, license verification and offline reopen', () async {
    final directory = Directory(path!);
    final materials = await loadDefaultV5Materials(cacheDirectory: directory);
    final license = (await SdkLicense.read(materials)).decodeForApp('8662');
    expect(license.requireKeyMaterial('common_key', length: 32).length, 32);
    expect(license.requireKeyMaterial('sign_key', length: 32).length, 32);
    final offline = MockClient((_) async => throw StateError('Offline cache expected'));
    addTearDown(offline.close);
    final reopened = await loadDefaultV5Materials(cacheDirectory: directory, client: offline);
    expect(reopened.profile.sha256, materials.profile.sha256);
    expect((await SdkLicense.read(reopened)).decodeForApp('8662').licenseId, license.licenseId);
  }, skip: path == null ? 'Explicit diagnostic material cache path required.' : false, timeout: const Timeout(Duration(minutes: 3)));
}
