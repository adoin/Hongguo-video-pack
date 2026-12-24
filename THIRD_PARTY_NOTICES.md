# Third-party notices

## Community and project inspiration

The author originally used MiniReel, shared in the [LINUX DO community](https://linux.do/), and encountered search pagination and playback failures during that personal use. Those experiences motivated this project's own observation and adaptation of the Hongguo website and App interfaces. They are not a claim about MiniReel's current behavior. See the [MiniReel community topic](https://linux.do/t/topic/3028726).

Thanks to the MiniReel authors and LINUX DO for the inspiration and community discussion. MiniReel is acknowledged here as product inspiration, separately from the reused open-source implementations listed below. No MiniReel client binary, private source, account or device identity is included.

## Reused software and licenses

- The opt-in runtime registration profile in `lib/data/visitor_identity.dart` references the anonymous request metadata documented in `LiuWQ0809/hongguo-android`, commit `1267cdb`, `app/src/main/java/com/hongguo/api/service/PlaybackDevice.java` (GPL-3.0-only). This experiment keeps settings and route handling independently implemented. The reference Java probe and official APK/native libraries are not distributed or required by the application. Source: https://github.com/LiuWQ0809/hongguo-android/tree/1267cdb .

- Playback Argus/Ladon adaptation: `kotlin-tv/core/.../PlayerSigner.kt` and published synthetic test vectors from `seanminjie-del/hongguoTV-livingroom`, commit `52901f74586af3438e253aa03f119e43603ce73e` (2026-11-12), GPL-3.0-only. Upstream credits `N3urda/hongguoTV` commit `7444bb01` and `ch6vip/fqapp` Rust signing implementations. This project adds the JavaScript port, Android bridge and GET/video-tab response adaptation. Source: https://github.com/seanminjie-del/hongguoTV-livingroom/commit/52901f74586af3438e253aa03f119e43603ce73e . No captured identity, cookie or reusable request signature is distributed; offline vectors use public synthetic inputs.

- WebDAV credentials use `flutter_secure_storage` 10.0.0, BSD-3-Clause: https://github.com/juliansteenbakker/flutter_secure_storage . The Windows DPAPI Dart backend from `flutter_secure_storage_windows` 4.1.0 is included under `vendor/flutter_secure_storage_windows/` with its license; only its plugin manifest is changed to exclude the unused legacy C++/ATL migration bridge. Android retains the upstream Keystore-based encryption implementation. No WebDAV credentials are distributed.

The protocol adapters include code adapted from:

- `seanminjie-del/hongguoTV-livingroom`, commit `76eeaa9b964359fe6ed3f4a2b6f79ffb11f35761`: `server/vendor/hongguo.cjs` and Kotlin core `Signer.kt`, `AesV3.kt`, `Bytes.kt`, `VendorConstants.kt`. These implementations derive from drpys commit `22261adfa31435e3b3ef5a730b8a2a75bcaf1715` and are GPL-3.0-only. Source: https://github.com/seanminjie-del/hongguoTV-livingroom . The license is included in `licenses/GPL-3.0.txt`.
- Protocol changes in this project: request packaging, Flutter platform bridge, version parameters, signing-worker packaging, URL/content-key adapters, and application integration. Modified sources are shipped with the application source bundle. No MiniReel executable, source, account or stored device identity is distributed.
- FFmpegKit community continuation `ffmpeg_kit_flutter_new` and its full-GPL FFmpeg libraries: https://github.com/sk3llo/ffmpeg_kit_flutter . This distribution uses GPL-enabled codecs. Preserve the applicable licenses and provide corresponding source when redistributing.
- Windows signing runtime Node.js: https://nodejs.org/ , MIT and bundled third-party notices. Its LICENSE accompanies the portable distribution under `runtime/`.
- Flutter/Dart and all pub dependencies retain their respective notices, accessible from the application's About / Licenses dialog.
- Embedded playback uses `media_kit` 1.2.6, `media_kit_video` 2.0.1 and `media_kit_libs_video` 1.0.7, MIT-licensed Flutter wrappers: https://github.com/media-kit/media-kit . Wrapper license copies are included under `licenses/media_kit/`.
- The bundled native libmpv and its FFmpeg codecs retain their own GPL/LGPL and third-party terms. The Windows binary is the unmodified `2023-09-24` x86_64 build from https://github.com/media-kit/libmpv-win32-video-build/releases/tag/2023-09-24 ; Android libraries are the unmodified `v1.1.7` builds from https://github.com/media-kit/libmpv-android-video-build/releases/tag/v1.1.7 . Corresponding build recipes and source references are maintained in those repositories; mpv source is https://github.com/mpv-player/mpv . Do not describe the native libraries as covered solely by the wrappers' MIT license. Application source, dependency lockfile and reproducible build instructions accompany the distribution.

Application distributions containing the GPL adapters and media libraries must be redistributed consistently with their GPL terms, including corresponding source and notices. The acceptance package is delivered with this repository's application source and reproducible build instructions.

## Playback v5 signer used by the built-in resolver

`assets/protocol/v5/playback-v5-sign.js`, `playback-v5-carrier.js` and
`playback-v5-constants.json` are the GPL-3.0-only playback signer published in
[aston314/hongguo-tv](https://github.com/aston314/hongguo-tv) (`webos/service/`,
main branch as of 2026-12-09). That port adapts
[N3urda/hongguoTV](https://github.com/N3urda/hongguoTV) commit `18c37c2`
(`Signer.kt`, `AesV3.kt`, `V5Constants.kt`, derived from drpys `22261ad`).
The official device envelope inside `playback-v5-sign.js` additionally adapts
[OOIUa/hongguo-android](https://github.com/OOIUa/hongguo-android) v0.8.0 commit
`12e373137e33f0155cbc33484dfdfdfa632c9906` (`MobilePlayerV5.kt`), also
GPL-3.0-only. The only local edit is the `passport` import: upstream
`passport-sign.js` has no license grant and is not included.
`passport-shim.js` and `tv_worker.cjs` are project code; the shim implements
standard SM3 (GM/T 0004-2012) and the branch mixer the GPL signer calls.
`lib/data/v5_playback_signer.dart` is the pure Dart port of those same GPL
modules plus the shim. It is the signer used on Android and Windows.
`tv_worker.cjs` stays only so tests can compare that port with Node.
The later `signKeysMyDouyin` envelope follows the GPL-3.0-only
`webos/service/playback-v5-sign.js` in
[aston314/hongguo-tv](https://github.com/aston314/hongguo-tv) as of
2026-12-24. That envelope adapts the Apache-2.0 MyDouyin V5 profile from
[margbug01/MyDouyin](https://github.com/margbug01/MyDouyin) commit
`fe6d00e4c8d74cb9c3afd9e1d2a5671d719e8d56`. The Apache-2.0 text is in
`licenses/Apache-2.0-MyDouyin.txt`. Catalog assembly for
`POST /novel/player/multi_video_detail/player/v1` follows the observed
request sequence in that same GPL source tree.
`test/fixtures/signing-v5-official.json` is the upstream synthetic vector file
`core/internal/jsresolver/testdata/signing-v5-official.json` (clock
`1800000000000`, nonce `synthetic`, random words `0x80000000`). It contains no
registered identity, account, media address or content key. Preserve this
notice and `licenses/GPL-3.0.txt` when distributing the signer.

The releases repository [aston314/hongguo-tv-releases](https://github.com/aston314/hongguo-tv-releases)
ships the generated resolver bundle and profile without a repository license.
Those generated files were inspected to see which request actually returns a
model, and are not copied into this tree. Catalog and player request assembly
in `lib/data/tv_resolver.dart` follows that observed sequence.

## OpenHongguo

The Android playback plug-in and the Windows playback helper use
[OpenHongguo v0.4.2](https://github.com/beilunyang/openhongguo/tree/v0.4.2),
Copyright 2026 beilunyang. See `licenses/OpenHongguo-LICENSE.txt` for the
upstream license text. The [upstream usage statement](https://github.com/beilunyang/openhongguo/tree/v0.4.2#免责声明)
describes the SDK as intended for learning and research and prohibits commercial use,
unlawful use, infringement, and large-scale collection. Hongputao is distributed
free of charge, without advertising or paid features. The application source
retains the GPL-3.0-only license.

The native SDK build applies the Go and Flutter changes from [PR #19](https://github.com/beilunyang/openhongguo/pull/19)
at commit `113f076383f5f1b6cb14943806625b53bff2ec1f` for theater cards, and applies
the [PR #16](https://github.com/beilunyang/openhongguo/pull/16) patch from commit
`3dc401af105cea273ea63f34047bc0d9e685c667` for the video-tab fallback.
The build script and patches are included under `scripts/`, including a local
fix for a duplicate Dart field in the theater PR's bindings.

The native Go runtime and gomobile code use the Go BSD license.
See `licenses/Go-LICENSE.txt`.
