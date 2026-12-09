// SPDX-License-Identifier: GPL-3.0-only
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../services/app_storage.dart';
import '../runtime_playback_provider.dart';
import 'apk_materials.dart';
import 'default_materials.dart';
import 'envelope_cipher.dart';
import 'hash_field13.dart';
import 'header_security.dart';
import 'installation.dart';
import 'ladon.dart';
import 'model_source.dart';
import 'sdk_exchange.dart';
import 'sdk_license.dart';
import 'sdi_payload.dart';
import 'sdi_session_coordinator.dart';
import 'signing.dart';
import 'source_profile.dart';
import 'wire.dart';

/// Opens SDK material and installation storage on the first playback request.
final class V5DesktopPlayback implements RuntimePlaybackProvider {
  V5DesktopPlayback(this.client);

  final http.Client client;
  Future<V5ModelSource>? _pending;

  @override
  Future<Map<String, dynamic>> fetchModel(String episodeId) async {
    final pending = _pending ??= _open();
    final V5ModelSource source;
    try {
      source = await pending;
    } catch (_) {
      if (identical(_pending, pending)) _pending = null;
      rethrow;
    }
    return source.fetchModel(episodeId);
  }

  Future<V5ModelSource> _open() async {
    const profile = V5SourceProfile.desktop;
    final support = await appSupportDirectory();
    final materials = await loadDefaultV5Materials(
      cacheDirectory: Directory(p.join(support.path, 'data', 'v5-materials')),
    );
    final license = (await SdkLicense.read(materials)).decodeForApp('8662');
    final native = await materials.readNativeLibrary();
    final calculator = V5Field13Calculator.fromNativeBytes(native);
    final tables = V5CipherTables.fromNative(native);
    final coordinator = SdiSessionCoordinator(
      sdkMaterialVersion:
          materials.profile.entries[ApkMaterial.nativeLibrary]!.sha256,
      exchange: SdkExchange(
        client: client,
        codec: SdiType2Codec(
          commonKey: license.requireKeyMaterial('common_key', length: 32),
        ),
        licenseId: license.licenseId,
        profile: profile.query,
        headersForRequest: (_) async => const {'lc': '101'},
      ),
    );
    final installations = V5InstallationStore(
      storage: SecureV5InstallationStorage(),
      client: client,
      registrationHeader: profile.registrationHeader,
      userAgent: profile.userAgent,
    );
    final ladon = V5LadonState();
    final random = Random.secure();
    final security = V5HeaderSecurity(
      profile: profile,
      license: license,
      tables: tables,
      magic: native.sublist(0x665f0, 0x66600),
      prepareSession: (installation) async {
        final visitor = installation.visitor;
        final session = await coordinator.prepare(
          deviceId: visitor.deviceId,
          installId: visitor.installId,
          cdid: installation.cdid,
          egdi: installation.egdi,
        );
        final report = WireWriter()
          ..signed(
            1,
            BigInt.from(session.verifiedAt.millisecondsSinceEpoch ~/ 1000),
          )
          ..signed(4, BigInt.from(session.statusCode));
        // Accepted SDK exchanges observed in the playback capture carry enum 3.
        if (session.statusCode == 200) report.number(2, 3);
        return V5SigningSession(
          deviceId: visitor.deviceId,
          installId: visitor.installId,
          ticket: session.ticket,
          statusCode: session.statusCode,
          exchangeReport: report.finish(),
          // Both observed successful batch playback requests used this mode.
          // The SDI response status alone does not determine it.
          mode: V5GorgonMode(0x40, 0x81),
        );
      },
      field13: (input) => _computeField13(calculator, input),
      ladon: (timestamp) => V5LadonState.encodeWord(
        ladon.nextWord(
          khronos: timestamp,
          scratchAddress: random.nextInt(1 << 24) << 4,
        ),
      ),
    );
    return V5ModelSource(
      client: client,
      installations: installations,
      security: security,
      profile: profile.query,
      userAgent: profile.userAgent,
      host: 'api5-normal-sinfonlinec.fqnovel.com',
    );
  }
}

// Keep the isolate closure out of _open's scope. That scope also owns the
// network client and secure storage, which cannot be sent to another isolate.
Future<List<int>> _computeField13(
  V5Field13Calculator calculator,
  V5RequestInput input,
) async {
  final query = input.querySm3;
  final body = input.bodyMd5;
  final timestamp = input.khronos;
  try {
    return await Isolate.run(
      () => calculator.compute(
        querySm3: query,
        bodyMd5: body,
        khronos: timestamp,
      ),
    );
  } on FormatException catch (error) {
    final reason = error.message;
    throw V5SourceFailure(
      'signing',
      RegExp(r'^[A-Za-z0-9 ():/_-]{1,100}$').hasMatch(reason)
          ? reason
          : 'field13_format',
    );
  }
}
