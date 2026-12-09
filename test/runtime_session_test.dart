import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hongguo_studio/data/hongguo_client.dart';
import 'package:hongguo_studio/data/official_runtime_session.dart';
import 'package:hongguo_studio/data/request_signer.dart';
import 'package:hongguo_studio/data/visitor_identity.dart';
import 'package:hongguo_studio/domain/drama.dart';

class Visitors extends VisitorIdentityProvider {
  int calls = 0;
  String did = '1000000000000001';
  @override
  Future<RegisteredVisitor> get({RegisteredVisitor? rejected}) async {
    calls++;
    return RegisteredVisitor(did, '2000000000000001');
  }
}

class RuntimeSigner implements RuntimeRequestSigner {
  @override
  Future<SignedRequest> signRuntime(
    Uri uri,
    String body,
    Map<String, String> device,
  ) async => SignedRequest(uri, {}, body);
}

http.Response response(Object obj) => http.Response(
  jsonEncode(obj),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);
Map<String, dynamic> settings(
  int time, {
  Map<String, dynamic> values = const {},
}) => {
  'message': 'success',
  'data': {
    'settings': values,
    'settings_time': time,
    'ctx_infos': 'public-test-context',
  },
};
Map<String, dynamic> model(String episode) => {
  'code': 0,
  'data': {
    episode: {
      'video_model': {
        'duration': 123,
        'video_list': [
          {
            'main_url': 'https://media.example.test/video.mp4',
            'video_meta': {
              'definition': '720p',
              'codec_type': 'h264',
              'vwidth': 1280,
              'vheight': 720,
            },
          },
        ],
      },
    },
  },
};

void main() {
  late Directory folder;
  setUp(() async {
    final base = Platform.isWindows
        ? Directory('D:/tmp/hongputao-runtime-tests')
        : Directory.systemTemp;
    await base.create(recursive: true);
    folder = await base.createTemp('unit-');
  });
  tearDown(() async {
    await folder.delete(recursive: true);
  });

  test(
    'settings drive scene routing and model flows through the real source parser',
    () async {
      var settingsCalls = 0, abCalls = 0;
      final transport = RegistrationSessionClient(
        MockClient((r) async {
          if (r.url.host == 'is.snssdk.com') {
            settingsCalls++;
            expect(r.bodyBytes, [0]);
            return response(settings(1));
          }
          if (r.url.path.contains('/ab/config')) {
            abCalls++;
            expect(
              jsonDecode(r.body)['ab_keys'],
              contains(OfficialRuntimeSession.routeKey),
            );
            return response({
              'code': 0,
              'data': {
                'ab_result': {
                  OfficialRuntimeSession.routeKey: '{"enable":true}',
                },
              },
            });
          }
          expect(r.url.path, '/novel/player/multi_video_model/player/v1/');
          final body = jsonDecode(r.body);
          expect(body['dr_scene'], 'player');
          return response(model(body['mixed_video_id_map']['1004'][0]));
        }),
      );
      final session = OfficialRuntimeSession(
        identities: Visitors(),
        signer: RuntimeSigner(),
        client: transport,
      );
      final client = HongguoClient(runtime: session);
      try {
        final results = await Future.wait([
          client.fetchVariants(const Episode('1', 1)),
          client.fetchVariants(const Episode('2', 2)),
        ]);
        expect(
          results.every(
            (r) => r.single.quality == 720 && r.single.width == 1280,
          ),
          isTrue,
        );
        expect(settingsCalls, 1);
        expect(abCalls, 1);
      } finally {
        client.close();
        transport.close();
      }
    },
  );

  test(
    'refresh preserves context, accepts deletion and never persists unknown config',
    () async {
      var time = DateTime.utc(2026, 1, 1), calls = 0;
      final transport = RegistrationSessionClient(
        MockClient((r) async {
          if (r.url.host == 'is.snssdk.com') {
            calls++;
            if (calls == 2) {
              expect(r.url.queryParameters['ctx_infos'], 'public-test-context');
              expect(r.url.queryParameters['settings_time'], '1');
            }
            return response(
              settings(
                calls,
                values: calls == 1
                    ? {
                        OfficialRuntimeSession.routeKey: {'enable': true},
                        'unrelated_secret': 'not-to-be-saved',
                      }
                    : {
                        '__null': [OfficialRuntimeSession.routeKey],
                      },
              ),
            );
          }
          if (r.url.path.contains('/ab/config')) {
            return response({
              'code': 0,
              'data': {'ab_result': {}},
            });
          }
          expect(
            r.url.path,
            calls == 1
                ? '/novel/player/multi_video_model/player/v1/'
                : '/novel/player/multi_video_model/v1/',
          );
          return response(model('1'));
        }),
      );
      final file = File('${folder.path}/settings.json');
      final session = OfficialRuntimeSession(
        identities: Visitors(),
        signer: RuntimeSigner(),
        client: transport,
        cacheFile: file,
        now: () => time,
      );
      try {
        await session.fetchModel('1');
        expect(await file.readAsString(), isNot(contains('unrelated_secret')));
        time = time.add(const Duration(minutes: 11));
        await session.fetchModel('1');
        expect(session.sceneRouting, isFalse);
        expect(session.settingsTime, 2);
      } finally {
        transport.close();
      }
    },
  );

  test(
    'restarts revalidate cached settings and a different visitor cannot inherit them',
    () async {
      var step = 0;
      final visitor = Visitors();
      final file = File('${folder.path}/settings.json');
      final transport = RegistrationSessionClient(
        MockClient((r) async {
          if (r.url.host == 'is.snssdk.com') {
            step++;
            expect(
              r.url.queryParameters['settings_time'],
              step == 2 ? '1' : '0',
            );
            expect(r.url.queryParameters.containsKey('ctx_infos'), step == 2);
            return response(settings(step));
          }
          if (r.url.path.contains('/ab/config')) {
            return response({
              'code': 0,
              'data': {'ab_result': {}},
            });
          }
          return response(model('1'));
        }),
      );
      try {
        for (var i = 0; i < 3; i++) {
          if (i == 2) visitor.did = '1000000000000002';
          final s = OfficialRuntimeSession(
            identities: visitor,
            signer: RuntimeSigner(),
            client: transport,
            cacheFile: file,
          );
          await s.fetchModel('1');
        }
        expect(step, 3);
      } finally {
        transport.close();
      }
    },
  );

  test(
    'empty model is reported once without registering a replacement or changing route',
    () async {
      var models = 0;
      final visitor = Visitors();
      final transport = RegistrationSessionClient(
        MockClient((r) async {
          if (r.url.host == 'is.snssdk.com') return response(settings(1));
          if (r.url.path.contains('/ab/config')) {
            return response({
              'code': 0,
              'data': {'ab_result': {}},
            });
          }
          models++;
          return http.Response('', 200);
        }),
      );
      final session = OfficialRuntimeSession(
        identities: visitor,
        signer: RuntimeSigner(),
        client: transport,
      );
      try {
        await expectLater(
          session.fetchModel('1'),
          throwsA(
            isA<RuntimePlaybackFailure>()
                .having((e) => e.stage, 'stage', 'model')
                .having((e) => e.reason, 'reason', 'empty_response'),
          ),
        );
        expect(visitor.calls, 1);
        expect(models, 1);
      } finally {
        transport.close();
      }
    },
  );

  test(
    'registration cookie jar only accepts own non-account fields and clears on renewal',
    () async {
      var calls = 0;
      final transport = RegistrationSessionClient(
        MockClient(
          (r) async => http.Response(
            '{}',
            200,
            headers: ++calls == 1
                ? {
                    'set-cookie':
                        'install_id=synthetic; Path=/, sessionid=account-should-be-ignored; Path=/, store-region=cn; Path=/',
                  }
                : {},
          ),
        ),
      );
      try {
        await transport.post(
          Uri.https(
            'log5-applog-lf.fqnovel.com',
            '/service/2/device_register/',
          ),
        );
        expect(
          transport.playbackCookie,
          'install_id=synthetic; store-region=cn',
        );
        await transport.post(
          Uri.https(
            'log5-applog-lf.fqnovel.com',
            '/service/2/device_register/',
          ),
        );
        expect(transport.playbackCookie, isEmpty);
      } finally {
        transport.close();
      }
    },
  );
}
