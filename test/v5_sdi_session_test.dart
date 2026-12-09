import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_studio/data/v5/sdi_session.dart';

final binding = SdiSession.bindInstallation(
  applicationId: 'synthetic-app',
  installationId: 'synthetic-installation',
  deviceId: 'synthetic-device',
  sdkMaterialVersion: 'synthetic-material-v1',
);
final otherBinding = 'a' * 64;
final start = DateTime.utc(2026, 1, 1);

SdiSession ticket({
  String? owner,
  int version = 1,
  int byte = 7,
  DateTime? acquired,
  DateTime? expires,
  bool unknownExpiry = false,
}) => SdiSession(
  installationBinding: owner ?? binding,
  materialVersion: version,
  material: [byte],
  acquiredAt: acquired ?? start,
  expiresAt: unknownExpiry
      ? null
      : expires ?? start.add(const Duration(hours: 1)),
);

class MemoryStore implements SdiSessionStore {
  SdiSession? value;
  int reads = 0, writes = 0, deletes = 0;
  bool failWrite = false;
  @override
  Future<SdiSession?> read(String binding) async {
    reads++;
    return value;
  }

  @override
  Future<void> write(SdiSession session) async {
    if (failWrite) throw StateError('synthetic storage failure');
    writes++;
    value = session;
  }

  @override
  Future<void> delete(String binding) async {
    deletes++;
    value = null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'secure store survives a new manager without repeating valid exchange',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final store = SecureSdiSessionStore();
      var calls = 0;
      SdiSessionManager manager() => SdiSessionManager(
        installationBinding: binding,
        materialVersion: 1,
        store: store,
        clock: () => start,
        exchange: (_) async {
          calls++;
          return ticket();
        },
      );
      await manager().ensure();
      expect((await manager().ensure()).material, [7]);
      expect(calls, 1);
      await manager().invalidate();
      expect(await store.read(binding), isNull);
    },
  );

  test(
    'one exchange serves concurrent callers and mutation cannot corrupt it',
    () async {
      final store = MemoryStore();
      final gate = Completer<SdiSession>();
      var calls = 0;
      final manager = SdiSessionManager(
        installationBinding: binding,
        materialVersion: 1,
        store: store,
        clock: () => start,
        exchange: (_) {
          calls++;
          return gate.future;
        },
      );
      final first = manager.ensure(),
          second = manager.ensure(forceRefresh: true);
      expect(identical(first, second), isTrue);
      gate.complete(ticket());
      final values = await Future.wait([first, second]);
      values[0].material[0] = 9;
      expect(values[1].material, [7]);
      expect(calls, 1);
      expect(store.writes, 1);
    },
  );

  test(
    'expired tickets refresh and installation/version mismatches fail closed',
    () async {
      final store = MemoryStore()..value = ticket();
      var now = start.add(const Duration(hours: 1));
      SdiSession? previous;
      final manager = SdiSessionManager(
        installationBinding: binding,
        materialVersion: 1,
        store: store,
        clock: () => now,
        exchange: (old) async {
          previous = old;
          return ticket(
            acquired: now,
            expires: now.add(const Duration(hours: 1)),
          );
        },
      );
      await manager.ensure();
      expect(previous, isNotNull);
      expect(store.writes, 1);
      for (final invalid in [ticket(owner: otherBinding), ticket(version: 2)]) {
        store.value = invalid;
        final changed = SdiSessionManager(
          installationBinding: binding,
          materialVersion: 1,
          store: store,
          clock: () => now,
          exchange: (_) async => fail('must reject stored identity'),
        );
        await expectLater(changed.ensure(), throwsA(isA<SdiSessionFailure>()));
      }
    },
  );

  test(
    'unknown lifetime is saved but requires explicit exchange on every use',
    () async {
      final store = MemoryStore();
      var calls = 0;
      final manager = SdiSessionManager(
        installationBinding: binding,
        materialVersion: 1,
        store: store,
        clock: () => start,
        exchange: (_) async {
          calls++;
          return ticket(unknownExpiry: true);
        },
      );
      expect((await manager.ensure()).expiresAt, isNull);
      await manager.ensure();
      expect(calls, 2);
      expect(store.value!.isUsableAt(start), isFalse);
    },
  );

  test(
    'network and storage failures preserve previous valid session',
    () async {
      final store = MemoryStore()..value = ticket();
      var networkFails = true;
      final manager = SdiSessionManager(
        installationBinding: binding,
        materialVersion: 1,
        store: store,
        clock: () => start,
        exchange: (_) async {
          if (networkFails) throw StateError('synthetic network failure');
          return ticket(byte: 8);
        },
      );
      await expectLater(
        manager.ensure(forceRefresh: true),
        throwsA(
          isA<SdiSessionFailure>().having((e) => e.stage, 'stage', 'exchange'),
        ),
      );
      expect((await manager.ensure()).material, [7]);
      networkFails = false;
      store.failWrite = true;
      await expectLater(
        manager.ensure(forceRefresh: true),
        throwsA(
          isA<SdiSessionFailure>().having(
            (e) => e.stage,
            'stage',
            'store_write',
          ),
        ),
      );
      expect((await manager.ensure()).material, [7]);
      expect(store.value!.material, [7]);
    },
  );

  test(
    'invalidation cannot let an in-flight exchange resurrect stored state',
    () async {
      final store = MemoryStore();
      final gate = Completer<SdiSession>();
      final manager = SdiSessionManager(
        installationBinding: binding,
        materialVersion: 1,
        store: store,
        clock: () => start,
        exchange: (_) => gate.future,
      );
      final operation = manager.ensure();
      final rejected = expectLater(
        operation,
        throwsA(isA<SdiSessionFailure>()),
      );
      await Future<void>.delayed(Duration.zero);
      final invalidated = manager.invalidate();
      gate.complete(ticket());
      await rejected;
      await invalidated;
      expect(store.value, isNull);
      expect(store.writes, 0);
      expect(store.deletes, 1);
    },
  );

  test(
    'corrupt or cross-installation secure records are rejected without leakage',
    () async {
      final key = 'hongputao.sdi.v1.$binding';
      for (final record in [
        'sensitive-invalid-json',
        jsonEncode({'format': 2}),
        jsonEncode({
          'format': 1,
          'binding': otherBinding,
          'materialVersion': 1,
          'material': base64Encode([7]),
          'acquiredAt': start.millisecondsSinceEpoch,
          'expiresAt': start
              .add(const Duration(hours: 1))
              .millisecondsSinceEpoch,
        }),
      ]) {
        FlutterSecureStorage.setMockInitialValues({key: record});
        await expectLater(
          SecureSdiSessionStore().read(binding),
          throwsA(
            isA<SdiSessionFailure>().having(
              (e) => e.toString(),
              'redacted error',
              isNot(contains('sensitive')),
            ),
          ),
        );
      }
    },
  );

  test(
    'clock rollback and expired exchange results cannot become usable',
    () async {
      final store = MemoryStore();
      final manager = SdiSessionManager(
        installationBinding: binding,
        materialVersion: 1,
        store: store,
        clock: () => start.subtract(const Duration(seconds: 1)),
        exchange: (_) async => ticket(),
      );
      await expectLater(manager.ensure(), throwsA(isA<SdiSessionFailure>()));
      expect(store.value, isNull);
      expect(
        ticket().isUsableAt(start.subtract(const Duration(seconds: 1))),
        isFalse,
      );
      expect(ticket().isUsableAt(start.add(const Duration(hours: 1))), isFalse);
    },
  );
}
