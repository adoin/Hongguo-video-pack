// SPDX-License-Identifier: GPL-3.0-only
import 'dart:io';
import 'package:http/http.dart' as http;
import 'apk_materials.dart';
import 'http_apk_materials.dart';

/// Official update metadata named an n98 CDN URL; its redirect path identified
/// this direct official origin. Verified 2026-11-17: HTTPS 206, exact container
/// length, streamed whole-container SHA256, and every selected entry digest.
/// No tracking query or third-party redirect is required.
final officialV5MaterialDownload = OfficialApkDownload(
  uri: Uri.parse(
    'https://lf5-hongguo-app-ncdn-ncdn.bytetos.com/obj/rocketpackagebackup/hongguo_update_64_v7.4.1.32_e3fe728_KiBPBlYLnxWybLUWJlTeBonshkeqsH.apk',
  ),
  allowedHosts: {'lf5-hongguo-app-ncdn-ncdn.bytetos.com'},
  profile: OfficialApkProfile.hongguo74132,
);

Future<VerifiedApkMaterials> loadDefaultV5Materials({
  required Directory cacheDirectory,
  http.Client? client,
}) async {
  final imported = await ApkMaterialStore(
    cacheDirectory: cacheDirectory,
    profile: OfficialApkProfile.hongguo74332,
  ).open();
  if (imported != null) return imported;
  return loadVerifiedApkMaterials(
    cacheDirectory: cacheDirectory,
    profile: OfficialApkProfile.hongguo74132,
    download: officialV5MaterialDownload,
    client: client,
  );
}
