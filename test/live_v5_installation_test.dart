import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:hongguo_studio/data/v5/installation.dart';
import 'package:hongguo_studio/data/v5/source_profile.dart';

class DiagnosticInstallationStorage implements V5InstallationStorage {
  DiagnosticInstallationStorage(this.file);
  final File file;
  @override
  Future<String?> read() async => await file.exists() ? file.readAsString() : null;
  @override
  Future<void> write(String value) async {
    await file.parent.create(recursive: true);
    await file.writeAsString(value, flush: true);
  }
}

void main() {
  final path = Platform.environment['HONGGUO_V5_LIVE_INSTALLATION'];
  test('own v5 installation registration and persisted restart identity', () async {
    const profile = V5SourceProfile.desktop;
    final client = http.Client();
    addTearDown(client.close);
    final storage = DiagnosticInstallationStorage(File(path!));
    V5InstallationStore store() => V5InstallationStore(storage: storage, client: client, registrationHeader: profile.registrationHeader, userAgent: profile.userAgent);
    final first = await store().get();
    final second = await store().get();
    expect(first.visitor.deviceId, second.visitor.deviceId);
    expect(first.visitor.installId, second.visitor.installId);
    expect(first.cdid, second.cdid);
    expect(first.cookies, second.cookies);
  }, skip: path == null ? 'Explicit private diagnostic identity path required.' : false, timeout: const Timeout(Duration(seconds: 65)));
}
