import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'api_package.dart';

/// Pure Dart playback v5 signer shared by Android and desktop.
///
/// Port of the GPL-3.0-only modules in `assets/protocol/v5/`
/// (`playback-v5-sign.js`, `playback-v5-carrier.js`, `passport-shim.js`).
/// Fixed-entropy calls are byte-identical to that Node signer.
class V5PlaybackSigner {
  V5PlaybackSigner(
    this.constants, {
    Random? random,
    int? started,
    String? nonce,
    int? launch,
    int? pid,
    int? ppid,
    int? counter,
    this.source = '内置 ${ResolverMaterial.bundledVersion}',
  }) : _random = random ?? Random.secure(),
       started = started ?? DateTime.now().millisecondsSinceEpoch,
       nonce = nonce ?? _urlNonce(random ?? Random.secure()),
       launch = launch ?? 100 + (random ?? Random.secure()).nextInt(21),
       pid = pid ?? 3000 + (random ?? Random.secure()).nextInt(25000),
       ppid = ppid ?? 500 + (random ?? Random.secure()).nextInt(700),
       _counter = counter ?? 20 + (random ?? Random.secure()).nextInt(100);

  final V5Constants constants;

  /// `内置 1.0.0` or `远程 x.y.z`. Diagnostics only; not part of the signature.
  final String source;
  final Random _random;
  final int started;
  final String nonce;
  final int launch;
  final int pid;
  final int ppid;
  int _counter;

  static const signKeyOrder = [
    'aid',
    'app_name',
    'version_code',
    'version_name',
    'manifest_version_code',
    'channel',
    'device_platform',
    'device_type',
    'os_version',
    'update_version_code',
    'iid',
    'cdid',
    'device_id',
    '_rticket',
  ];

  V5Signed sign(Map<String, String> values, List<int> body, int stamp) =>
      signKeys(values, body, stamp, signKeyOrder);

  V5Signed signKeys(
    Map<String, String> values,
    List<int> body,
    int stamp,
    List<String> keys,
  ) => signFixed(
    values: values,
    body: body,
    stamp: stamp,
    keys: keys,
    words: List.generate(4, (_) => _random.nextInt(1 << 32)),
    nonce: nonce,
    started: started,
  );

  /// MyDouyin-compatible v5 envelope used by the current catalog and player routes.
  V5Signed signKeysMyDouyin(
    Map<String, String> values,
    List<int> body,
    int stamp,
    List<String> keys,
  ) => signFixed(
    values: values,
    body: body,
    stamp: stamp,
    keys: keys,
    words: List.generate(4, (_) => _random.nextInt(1 << 32)),
    nonce: nonce,
    started: started,
    mydouyin: true,
    launch: launch,
    pid: pid,
    ppid: ppid,
    counter: _counter,
  );

  /// Same steps as Node `sign` / `signKeys` / `signOfficial`, with entropy fixed.
  V5Signed signFixed({
    required Map<String, String> values,
    required List<int> body,
    required int stamp,
    required List<int> words,
    required String nonce,
    required int started,
    List<String>? keys,
    bool official = false,
    bool mydouyin = false,
    int? now,
    int? launch,
    int? pid,
    int? ppid,
    int? counter,
  }) {
    final tuned = _tuneKeys(
      values,
      body,
      stamp,
      keys ?? signKeyOrder,
      official: official,
      preserveStar: mydouyin,
    );
    final ts = u32(stamp ~/ 1000);
    final process = _Process(
      nonce,
      started,
      now ?? started,
      launch ?? this.launch,
      pid ?? this.pid,
      ppid ?? this.ppid,
      counter ?? _counter,
    );
    final signedWords = mydouyin
        ? [
            words[0] & 0x7fffffff,
            words[1] & 0x7fffffff,
            words[2] & 0x7fffffff,
            words[3],
          ]
        : words;
    final headers = <String, String>{
      'X-Khronos': '$ts',
      'X-Helios': helios(ts, words[3]),
      'X-Medusa': _medusa(
        values,
        ts,
        tuned.q,
        tuned.m,
        signedWords,
        process,
        official: official,
        mydouyin: mydouyin,
      ),
    };
    if (mydouyin) {
      _counter = process.counter;
      headers['X-SS-STUB'] = body.isEmpty
          ? _hex(tuned.m).toUpperCase()
          : md5.convert(body).toString().toUpperCase();
    } else if (!official || body.isNotEmpty) {
      headers['X-SS-STUB'] = _hex(tuned.m).toUpperCase();
    }
    return V5Signed(tuned.query, headers);
  }

  _Tuned _tuneKeys(
    Map<String, String> values,
    List<int> body,
    int stamp,
    List<String> keys, {
    bool official = false,
    bool preserveStar = false,
  }) {
    final bytes = Uint8List.fromList(body);
    for (var offset = 0; offset < 1024; offset++) {
      final query = keys
          .map((key) {
            final value = key == '_rticket'
                ? '${stamp + offset}'
                : values[key] ?? '';
            return '$key=${_encodeQuery(value, official: official || preserveStar)}';
          })
          .join('&');
      final branch = official
          ? _officialBranch(query, bytes, stamp ~/ 1000)
          : _branch(query, bytes, stamp ~/ 1000);
      if ((branch.iv & 15) == 12) {
        return _Tuned(query, branch.q, branch.m);
      }
    }
    throw StateError('unable to select v5 signature branch');
  }

  String helios(int ts, int nonce, {String license = '646637794'}) {
    final digest = md5
        .convert(_concat([_le32(nonce), utf8.encode('8662')]))
        .bytes;
    final raw = utf8.encode(_hex(Uint8List.fromList(digest)));
    final k = _readPair(raw, 0);
    var pending = [_readPair(raw, 8), _readPair(raw, 16), _readPair(raw, 24)];
    final rounds = <_Pair>[k];
    var key = k;
    for (var i = 0; i < 33; i++) {
      final x = _pairXor(_pairAdd(_pairRotr(pending[0], 8), key), _Pair(i, 0));
      pending = [pending[1], pending[2], x];
      key = _pairXor(x, _pairRotl(key, 3));
      rounds.add(key);
    }
    final text = utf8.encode('$ts-$license-8662');
    final pad = 16 - (text.length % 16);
    final plain = _concat([text, Uint8List(pad)..fillRange(0, pad, pad)]);
    final out = Uint8List(4 + plain.length);
    out.setRange(0, 4, _le32(nonce));
    for (var at = 0; at < plain.length; at += 16) {
      var a = _readPair(plain, at);
      var b = _readPair(plain, at + 8);
      for (final round in rounds) {
        b = _pairXor(round, _pairAdd(a, _pairRotr(b, 8)));
        a = _pairXor(b, _pairRotl(a, 3));
      }
      _writePair(out, 4 + at, a);
      _writePair(out, 12 + at, b);
    }
    return base64Encode(out);
  }

  String _medusa(
    Map<String, String> values,
    int ts,
    Uint8List q,
    Uint8List m,
    List<int> words,
    _Process process, {
    bool official = false,
    bool mydouyin = false,
  }) {
    final hash = _f13(q, m, ts);
    final message = mydouyin
        ? _myDouyinProto(values, ts, words[0], q, hash, process)
        : official
        ? _officialProto(values, ts, words[0], q, hash, process)
        : _proto(values, ts, words[0], q, hash, process);
    final signKey = constants.key;
    final magic = constants.magic;
    final derived = _sm3(_concat([signKey, _le32(words[1]), signKey]));
    final high = jsShrU(words[1], 16) & 255;
    final seed = _le32(
      jsNot(
        u32(jsShl(high, 11) | jsShrU(words[1], 24)) ^ jsShrU(high, 5) ^ high,
      ),
    );
    final flags = official ? _hexBytes('4480000000000000') : Uint8List(8);
    final reversed = Uint8List.fromList(
      [...flags, ..._xmxor(message, derived)].reversed.toList(),
    );
    for (var i = 0; i < reversed.length; i++) {
      reversed[i] ^= seed[(~i) & 3];
    }
    final check = u32(
      0x18000001 | jsShl(q[0] & 63, 14) | jsShl(hash[0] & 63, 8),
    );
    final packed = _concat([
      Uint8List.fromList([0xca]),
      _le32(words[2]),
      _le32(check),
      reversed,
      _le32(words[1]).sublist(2),
    ]);
    final encrypted = _carrier(
      packed,
      ts,
      Uint8List.fromList(md5.convert(signKey.sublist(0, 16)).bytes),
      Uint8List.fromList(md5.convert(signKey.sublist(16)).bytes),
    );
    final prefix = _concat([_le32(5), magic]);
    final timestamp = _le32(ts);
    for (var i = 0; i < prefix.length; i++) {
      prefix[i] ^= timestamp[i & 3];
    }
    return base64Encode(
      _concat([
        prefix,
        _le32(words[1]).sublist(0, 2),
        Uint8List.fromList([0, 1]),
        encrypted,
      ]),
    );
  }

  Uint8List _f13(Uint8List q, Uint8List m, int ts) {
    const seed = 0x9d4a97c2;
    final count = u32(seed + ts);
    final pad = Uint8List.fromList([0xfa, 0x45, 0x61, 0xd7]);
    for (var i = 0; i < 4; i++) {
      pad[i] = jsShrU(pad[i] * 257, (count + 2) & 7) & 255;
    }
    final data = _concat([q, m, _le32(ts), pad, _hexBytes('00000000000001a0')]);
    final words = List<int>.filled(128, 0);
    for (var i = 0; i < 16; i++) {
      words[i] = _readU32BE(data, i * 4);
    }
    for (var i = 0; i < 112; i++) {
      final x = words[i + 1];
      final y = words[i + 14];
      words[i + 16] = u32(
        words[i] +
            words[i + 9] +
            u32(rol(x, 14) ^ rol(x, 25) ^ jsShrU(x, 3)) +
            u32(rol(y, 13) ^ rol(y, 15) ^ jsShrU(y, 10)),
      );
    }
    const initialSource = [
      0x7aba4fc8,
      0x67166507,
      0x6403fa00,
      0x340f512f,
      984304912,
      3005047866,
      2874125293,
      2152413264,
    ];
    final initial = [for (final n in initialSource) rol(n, -(count & 31))];
    final d = [...initial];
    for (var i = 0; i < 96; i++) {
      final base = u32(seed + i);
      final n1 = u32(((d[4] ^ d[0]) & d[1]) ^ d[4]);
      final n2 = u32(rol(d[1], 26) ^ rol(d[1], 21) ^ rol(d[1], 7));
      final n4 = u32(
        words[base & 127] +
            n1 +
            n2 +
            rol(constants.hashTable[base & 63], -((count + 1) & 31)) +
            d[6],
      );
      final n5 = u32(rol(d[3], 30) ^ rol(d[3], 19) ^ rol(d[3], 10));
      final n6 = u32((d[3] & d[5]) | ((d[3] | d[5]) & d[2]));
      final old = d[7];
      final last = d.removeLast();
      d.insert(0, last);
      d[7] = u32(n5 + n6 + n4);
      d[0] = u32(old + n4);
    }
    final ret = Uint8List(32);
    final out = Uint8List(20);
    for (var i = 0; i < 8; i++) {
      _writeU32BE(ret, i * 4, u32(d[i] + initial[i]));
    }
    for (var i = 0; i < 16; i++) {
      out[i] = ret[i] ^ ret[i + 16];
    }
    var check = 0x20220420;
    for (var i = 0; i < 12; i++) {
      check = i.isOdd
          ? u32(jsShrU(check, 5) ^ check ^ jsNot(out[i] | jsShl(check, 11)))
          : u32(jsShrU(check, 3) ^ check ^ out[i] ^ jsShl(check, 7));
    }
    _writeU32LE(out, 16, u32((check | 4) ^ 0x1000000 | 0x20));
    return out;
  }

  Uint8List _proto(
    Map<String, String> values,
    int ts,
    int nonceWord,
    Uint8List q,
    Uint8List hash,
    _Process process,
  ) {
    final device = <int>[];
    final env = <int>[];
    final counters = <int>[];
    final p = <int>[];
    _sint(device, 1, 1);
    _sint(device, 2, 2);
    _text(device, 3, '8662');
    _text(device, 4, values['device_id'] ?? '');
    _text(device, 5, process.nonce);
    _text(device, 6, '!noperm!');
    _text(device, 12, 'Asia/Shanghai,8');
    _text(device, 13, 'zh_CN');
    _text(device, 22, values['os_version'] ?? '');
    _sint(device, 25, process.started);
    _text(device, 30, values['device_type'] ?? '');
    _text(device, 31, 'HONOR');
    _text(device, 32, values['device_type'] ?? '');
    _text(device, 34, 'HONOR');
    _text(env, 6, 'v04.10.03.04-bugfix');
    _text(env, 8, values['channel'] ?? '');
    _blob(env, 12, device);
    _text(env, 14, values['version_name'] ?? '');
    for (final n in [1, 2, 3, 5]) {
      _sint(counters, n, 1);
    }
    _blob(p, 1, constants.magic);
    _sint(p, 2, 5);
    _sint(p, 3, nonceWord);
    _text(p, 4, '8662');
    _text(p, 5, values['device_id'] ?? '');
    _text(p, 6, '646637794');
    _text(p, 7, values['version_name'] ?? '');
    _text(p, 8, 'v04.10.03-ml-android');
    _sint(p, 9, 0x040a0300);
    _blob(p, 10, Uint8List(8));
    _sint(p, 12, ts);
    _blob(p, 13, hash);
    _blob(p, 14, q.sublist(0, 6));
    _blob(p, 15, counters);
    _sint(p, 17, ts);
    _text(p, 20, 'none');
    _sint(p, 21, 369);
    _blob(p, 23, env);
    _text(
      p,
      24,
      '{"cmr":16777216,"cmr2":16777216,"un_h":11,"vpn":0,"kd":0,"dyn":"","do":1,"tk":true}',
    );
    return Uint8List.fromList(p);
  }

  Uint8List _officialProto(
    Map<String, String> values,
    int ts,
    int nonceWord,
    Uint8List q,
    Uint8List hash,
    _Process process,
  ) {
    final device = <int>[];
    final env = <int>[];
    final counters = <int>[];
    final sub = <int>[];
    final p = <int>[];
    var token = process.nonce;
    if (token.length != 25 || !token.startsWith('A')) {
      final padded = ('$token${'A' * 24}').substring(0, 24);
      token = 'A$padded';
    }
    final brand = values['device_brand'] ?? 'HONOR';
    final type = values['device_type'] ?? '';
    _sint(device, 1, 1);
    _sint(device, 2, 2);
    _text(device, 3, '8662');
    _text(device, 4, values['device_id'] ?? '');
    _text(device, 5, token);
    _text(device, 6, '!noperm!');
    _sint(device, 7, -888888);
    _sint(device, 8, -888888);
    _sint(device, 9, 3);
    _sint(device, 10, -888888);
    _text(device, 11, '!notset!');
    _text(device, 12, 'Asia/Shanghai,8');
    _text(device, 13, 'zh_CN');
    _sint(device, 14, 4);
    for (var i = 16; i <= 21; i++) {
      _varint(device, i * 8 + 5);
      device.addAll([0, 0, 0, 0]);
    }
    _text(device, 22, values['os_version'] ?? '');
    _sint(device, 23, 41);
    _sint(device, 24, 36);
    _sint(device, 25, process.started);
    _sint(device, 26, process.started);
    _sint(device, 27, process.started);
    _sint(device, 28, process.now);
    _sint(device, 29, -1);
    _text(device, 30, type);
    _text(device, 31, brand);
    _text(device, 32, type);
    _text(device, 33, type);
    _text(device, 34, brand);
    _text(device, 35, brand);
    _text(device, 36, brand);
    _sint(device, 38, 31);
    _sint(env, 1, process.launch);
    _sint(env, 2, 247235599);
    _sint(env, 3, 247235596);
    _sint(env, 5, 7);
    _text(env, 6, 'v04.10.03.04-bugfix');
    _sint(env, 7, process.pid);
    _text(env, 8, values['channel'] ?? '');
    _blob(env, 12, device);
    _sint(sub, 1, ts);
    _sint(sub, 2, -2);
    _sint(sub, 4, 200);
    _blob(env, 13, sub);
    _text(env, 14, values['version_name'] ?? '');
    _sint(counters, 1, 305);
    _sint(counters, 2, 4);
    _sint(counters, 3, 694367);
    _sint(counters, 5, 1621072674);
    _blob(p, 1, constants.magic);
    _sint(p, 2, 5);
    _sint(p, 3, nonceWord);
    _text(p, 4, '8662');
    _text(p, 5, values['device_id'] ?? '');
    _text(p, 6, '646637794');
    _text(p, 7, values['version_name'] ?? '');
    _text(p, 8, 'v04.10.03-ml-android');
    _sint(p, 9, 0x040a0300);
    _blob(p, 10, _hexBytes('4480000000000000'));
    _sint(p, 12, ts);
    _blob(p, 13, hash);
    _blob(p, 14, q.sublist(0, 6));
    _blob(p, 15, counters);
    _text(p, 16, token);
    _sint(p, 17, ts);
    _text(p, 20, 'none');
    _sint(p, 21, 312);
    _blob(p, 23, env);
    _text(
      p,
      24,
      '{"cmr":16777216,"cmr2":16777216,"un_h":11,"vpn":0,"kd":0,"dyn":"","do":1,"tk":true}',
    );
    return Uint8List.fromList(p);
  }

  Uint8List _myDouyinDevice(
    Map<String, String> values,
    _Process process,
    int nowMillis,
  ) {
    final digest = sha256
        .convert(utf8.encode('medusa-device\u0000${values['device_id'] ?? ''}'))
        .bytes;
    int pick(int i, int n) => _readU32LE(digest, i * 4) % n;
    final storage = _f32(
      const [106.83, 108.57, 229.36, 233.91, 487.62][pick(0, 5)] +
          _f32(pick(1, 400) / 1000),
    );
    final memory = _f32(
      const [5.37, 7.42, 11.18, 15.07][pick(2, 4)] + _f32(pick(3, 90) / 1000),
    );
    final install = 1795440816000 - 86400000 - pick(4, 20 * 86400000);
    final ratio = _f32(0.25 + _f32(pick(5, 500) / 1000));
    final device = <int>[];
    _sint(device, 1, 1);
    _text(device, 3, '8662');
    _text(device, 4, values['device_id'] ?? '');
    _text(device, 5, '!notset!');
    _text(device, 6, '!noperm!');
    _sint(device, 7, -888888);
    _sint(device, 8, -888888);
    _sint(device, 9, 2);
    _sint(device, 10, -888888);
    _text(device, 11, '!notset!');
    _text(device, 12, 'Asia/Shanghai,8');
    _text(device, 13, 'zh_CN');
    _sint(device, 14, 8);
    _float32(device, 16, storage);
    _float32(device, 17, _f32(storage * ratio));
    _float32(device, 18, memory);
    _float32(device, 19, _f32(0.35 + _f32(pick(6, 900) / 1000)));
    _float32(device, 20, _f32(storage * 2));
    _float32(device, 21, _f32(_f32(storage * ratio) * 2));
    _text(device, 22, values['os_version'] ?? '');
    _sint(device, 23, 60);
    _sint(device, 24, 10);
    _sint(device, 25, install);
    _sint(device, 26, process.started + 540);
    _sint(device, 27, install);
    _sint(device, 28, nowMillis);
    _sint(device, 29, 1);
    _text(device, 30, values['device_type'] ?? '');
    _text(device, 31, values['device_brand'] ?? '');
    _text(device, 32, '!notset!');
    _text(device, 33, '!notset!');
    _text(device, 34, '!notset!');
    _text(device, 35, values['device_brand'] ?? '');
    _text(device, 36, '!notset!');
    _sint(device, 38, 3);
    _sint(device, 40, process.started);
    return Uint8List.fromList(device);
  }

  Uint8List _myDouyinProto(
    Map<String, String> values,
    int ts,
    int nonceWord,
    Uint8List q,
    Uint8List hash,
    _Process process,
  ) {
    final device = _myDouyinDevice(
      values,
      process,
      ts * 1000 + (nonceWord % 1000),
    );
    final env = <int>[];
    var uptime = ts - (process.started ~/ 1000);
    if (uptime < 1) uptime = 1;
    process.counter += 1;
    final counters = <int>[];
    final p = <int>[];
    _sint(env, 1, uptime);
    _text(env, 6, 'v04.10.03.04-bugfix');
    _sint(env, 7, process.pid);
    _text(env, 8, values['channel'] ?? '');
    _blob(env, 12, device);
    _empty(env, 13);
    _text(env, 14, values['version_name'] ?? '');
    _sint(env, 15, process.ppid);
    _sint(env, 18, ts + 766353820);
    _sint(env, 19, ts + 16);
    _sint(env, 20, ts - 1072050540);
    _sint(counters, 1, process.counter);
    _sint(counters, 2, 5);
    _sint(counters, 3, 694367);
    _sint(counters, 5, 694367);
    _blob(p, 1, constants.magic);
    _sint(p, 2, 5);
    _sint(p, 3, nonceWord & 0x7fffffff);
    _text(p, 4, '8662');
    _text(p, 5, values['device_id'] ?? '');
    _text(p, 6, '646637794');
    _text(p, 7, values['version_name'] ?? '');
    _text(p, 8, 'v04.10.03-ml-android');
    _sint(p, 9, 0x040a0300);
    _blob(p, 10, Uint8List(8));
    _sint(p, 12, ts);
    _blob(p, 13, hash);
    _blob(p, 14, q.sublist(0, 6));
    _blob(p, 15, counters);
    _sint(p, 17, ts);
    _text(p, 20, 'none');
    _sint(p, 21, 369);
    _blob(p, 23, env);
    _text(
      p,
      24,
      '{"cmr":16777216,"cmr2":16777216,"un_h":2398682137,"vpn":0,"sts":27,"kd":0,"fkd":1963693275,"pd":1442983616,"lp":"2|520830913092|521433182354|2078052786776|1081701896","fl":"0|0|2523408538|2586339478|997724116|0|0|0|0|606600138","dyn":"","do":0,"tk":true}',
    );
    return Uint8List.fromList(p);
  }

  _Branch _branch(String query, Uint8List body, int ts) {
    final q = _sm3(utf8.encode(query));
    final m = body.isEmpty
        ? Uint8List(16)
        : Uint8List.fromList(md5.convert(body).bytes);
    final iv = _fold(_le32(ts), _fold(m, _fold(q, 0x20230928)));
    return _Branch(iv, q, m);
  }

  _Branch _officialBranch(String query, Uint8List body, int ts) {
    final q = _sm3(utf8.encode(query));
    final m = Uint8List.fromList(md5.convert(body).bytes);
    final iv = _fold(_le32(ts), _fold(m, _fold(q, 0x20230928)));
    return _Branch(iv, q, m);
  }

  Uint8List _carrier(Uint8List data, int ts, Uint8List key, Uint8List iv) {
    if (data.length < 248 || key.length != 16 || iv.length != 16) {
      throw StateError('signature payload is too short');
    }
    final branch = ts & 3;
    final box = constants.sbox.sublist(branch * 256, (branch + 1) * 256);
    const cons = [
      [2, 0, 3, 1],
      [1, 3, 2, 0],
      [3, 2, 1, 0],
      [2, 3, 1, 0],
    ];
    const orders = [
      [0, 9, 14, 15, 4, 13, 2, 7, 8, 1, 6, 3, 12, 5, 10, 11],
      [0, 9, 14, 11, 4, 13, 2, 3, 8, 1, 6, 15, 12, 5, 10, 7],
      [0, 9, 14, 3, 4, 13, 2, 15, 8, 1, 6, 11, 12, 5, 10, 7],
      [0, 9, 14, 15, 4, 13, 2, 3, 8, 1, 6, 11, 12, 5, 10, 7],
    ];
    const inits = [0xbbb5de72, 0xd4638d5b, 0x92a5f73b, 0x89f8a1c9];
    final con = cons[branch];
    final order = orders[branch];
    final init = inits[branch];
    final mk = Uint8List(48);
    var r = 8;
    for (var j = 0; j < 16; j++) {
      mk[j] = key[j] ^ (jsShrU(init, (j % 4) * 8) & 255);
    }
    for (var j = 4; j < 12; j++) {
      var prev = Uint8List.fromList(mk.sublist(j * 4 - 4, j * 4));
      if (j % 4 == 0) {
        prev = Uint8List.fromList([
          (jsShrU(init, r & 24) & 255) ^ box[prev[1]],
          box[prev[2]],
          box[prev[3]],
          box[prev[0]],
        ]);
      }
      r += 2;
      for (var k = 0; k < 4; k++) {
        mk[j * 4 + k] = prev[k] ^ mk[j * 4 + k - 16];
      }
    }
    Uint8List block(Uint8List src) {
      final b = Uint8List.fromList(src);
      void add(int base) {
        for (var z = 0; z < b.length; z++) {
          b[z] ^= mk[base + (z ~/ 4) * 4 + con[z % 4]];
        }
      }

      add(0);
      for (var round = 1; round <= 2; round++) {
        var prev = Uint8List.fromList(b);
        for (var z = 0; z < b.length; z++) {
          final index = order[z];
          b[z] = box[prev[con[index ~/ 4] * 4 + (index % 4)]];
        }
        if (round == 1) {
          prev = Uint8List.fromList(b);
          for (var z = 0; z < b.length; z++) {
            b[z] = prev[(z ~/ 4) * 4 + con[z % 4]];
          }
          int xt(int x) =>
              (x & 128) != 0 ? ((x << 1) ^ 0x1b) & 255 : (x << 1) & 255;
          for (var col = 0; col < 4; col++) {
            final aa = b[col];
            final cc = b[4 + col];
            final dd = b[8 + col];
            final ee = b[12 + col];
            final t = aa ^ cc ^ dd ^ ee;
            b[col] ^= t ^ xt(aa ^ cc);
            b[4 + col] ^= t ^ xt(cc ^ dd);
            b[8 + col] ^= t ^ xt(dd ^ ee);
            b[12 + col] ^= t ^ xt(ee ^ aa);
          }
        }
        add(round * 16);
      }
      for (var z = 0; z < b.length; z++) {
        b[z] ^= mk[16 + z];
      }
      return b;
    }

    const wire = [6, 5, 3, 4, 2, 7, 1, 0];
    const compact = [1, 7, 3, 6, 2, 0, 4, 5];
    final plain = Uint8List(32);
    for (var j = 0; j < 31; j++) {
      for (var k = 0; k < 8; k++) {
        plain[j] |= ((data[j * 8 + k] >> wire[k]) & 1) << compact[k];
      }
    }
    plain[31] = 1;
    var previous = Uint8List.fromList(iv);
    final encrypted = Uint8List(32);
    for (var j = 0; j < 32; j += 16) {
      for (var k = 0; k < 16; k++) {
        plain[j + k] ^= previous[k];
      }
      previous = block(plain.sublist(j, j + 16));
      encrypted.setRange(j, j + previous.length, previous);
    }
    final out = Uint8List(1 + data.length);
    out[0] = encrypted[31];
    out.setRange(1, out.length, data);
    for (var j = 0; j < 31; j++) {
      for (var k = 0; k < 8; k++) {
        final at = 1 + j * 8 + k;
        out[at] =
            (out[at] & ~(1 << wire[k])) |
            (((encrypted[j] >> compact[k]) & 1) << wire[k]);
      }
    }
    return out;
  }

  Uint8List _xmxor(Uint8List data, Uint8List key) {
    final out = Uint8List(data.length);
    for (var i = 0; i < data.length; i++) {
      final k = (i * 4) & 28;
      final a = key[k];
      final b = key[k + 1];
      var v = (jsNot(rol8(data[i], 4) + a) ^ b) & 255;
      v = (rol8(v, 3) + b) & 255;
      out[out.length - 1 - i] = jsNot(v ^ a) & 255;
    }
    final flag = out[out.length - 1] ^ out[out.length - 2];
    final old = out[0];
    out[0] = (out[0] + jsNot(flag)) & 255;
    out[1] = (out[1] + (out[0] ^ out[out.length - 1] ^ 254)) & 255;
    out[2] = (out[2] + ((flag - old) ^ rol8(out[1], 3) ^ 2)) & 255;
    for (var i = 0; i < out.length - 4; i++) {
      out[i + 3] =
          (out[i + 3] + jsNot(rol8(out[i + 2], 3) ^ out[i + 1] ^ (i + 3))) &
          255;
    }
    out[out.length - 1] ^= out[out.length - 2];
    var sum = 0;
    for (var i = 1; i < out.length; i++) {
      sum = (sum + out[i]) & 255;
    }
    out[0] = ((out[0] ^ out[1]) + sum) & 255;
    return out;
  }

  Uint8List _sm3(List<int> data) {
    final bitLength = data.length * 8;
    final padded = <int>[...data, 0x80];
    while (padded.length % 64 != 56) {
      padded.add(0);
    }
    padded.addAll(_be64(bitLength));
    var v = <int>[
      0x7380166f,
      0x4914b2b9,
      0x172442d7,
      0xda8a0600,
      0xa96f30bc,
      0x163138aa,
      0xe38dee4d,
      0xb0fb0e4e,
    ];
    int p0(int x) => u32(x ^ rol(x, 9) ^ rol(x, 17));
    int p1(int x) => u32(x ^ rol(x, 15) ^ rol(x, 23));
    final bytes = Uint8List.fromList(padded);
    for (var offset = 0; offset < bytes.length; offset += 64) {
      final w = List<int>.filled(68, 0);
      final wp = List<int>.filled(64, 0);
      for (var j = 0; j < 16; j++) {
        w[j] = _readU32BE(bytes, offset + j * 4);
      }
      for (var j = 16; j < 68; j++) {
        w[j] = u32(
          p1(w[j - 16] ^ w[j - 9] ^ rol(w[j - 3], 15)) ^
              rol(w[j - 13], 7) ^
              w[j - 6],
        );
      }
      for (var j = 0; j < 64; j++) {
        wp[j] = u32(w[j] ^ w[j + 4]);
      }
      var a = v[0],
          b = v[1],
          c = v[2],
          d = v[3],
          e = v[4],
          f = v[5],
          g = v[6],
          h = v[7];
      for (var j = 0; j < 64; j++) {
        final t = j < 16 ? 0x79cc4519 : 0x7a879d8a;
        final ff = j < 16 ? u32(a ^ b ^ c) : u32((a & b) | (a & c) | (b & c));
        final gg = j < 16 ? u32(e ^ f ^ g) : u32((e & f) | (jsNot(e) & g));
        final ss1 = rol(u32(rol(a, 12) + e + rol(t, j)), 7);
        final ss2 = u32(ss1 ^ rol(a, 12));
        final tt1 = u32(ff + d + ss2 + wp[j]);
        final tt2 = u32(gg + h + ss1 + w[j]);
        d = c;
        c = rol(b, 9);
        b = a;
        a = tt1;
        h = g;
        g = rol(f, 19);
        f = e;
        e = p0(tt2);
      }
      v = [
        u32(v[0] ^ a),
        u32(v[1] ^ b),
        u32(v[2] ^ c),
        u32(v[3] ^ d),
        u32(v[4] ^ e),
        u32(v[5] ^ f),
        u32(v[6] ^ g),
        u32(v[7] ^ h),
      ];
    }
    final out = Uint8List(32);
    for (var k = 0; k < 8; k++) {
      _writeU32BE(out, k * 4, v[k]);
    }
    return out;
  }
}

class V5Constants {
  V5Constants(this.magic, this.key, this.sbox, this.hashTable);
  final Uint8List magic, key, sbox;
  final List<int> hashTable;

  factory V5Constants.fromJson(Map<dynamic, dynamic> json) {
    final table = json['hashTable'];
    if (table is! List || table.length != 64) {
      throw const FormatException('v5 hash table');
    }
    return V5Constants(
      _hexBytes(json['magic'] as String),
      _hexBytes(json['key'] as String),
      _hexBytes(json['sbox'] as String),
      [for (final value in table) value as int],
    );
  }
}

class V5Signed {
  const V5Signed(this.query, this.headers);
  final String query;
  final Map<String, String> headers;
}

class _Process {
  _Process(
    this.nonce,
    this.started,
    this.now,
    this.launch,
    this.pid,
    this.ppid,
    this.counter,
  );
  final String nonce;
  final int started, now, launch, pid, ppid;
  int counter;
}

class _Tuned {
  const _Tuned(this.query, this.q, this.m);
  final String query;
  final Uint8List q, m;
}

class _Branch {
  const _Branch(this.iv, this.q, this.m);
  final int iv;
  final Uint8List q, m;
}

class _Pair {
  const _Pair(this.lo, this.hi);
  final int lo, hi;
}

int u32(int x) => x & 0xFFFFFFFF;

int jsNot(int x) => u32(~u32(x));

int jsShl(int x, int n) => u32(u32(x) << (n & 31));

int jsShrU(int x, int n) {
  final shift = n & 31;
  if (shift == 0) return u32(x);
  return u32(x) >> shift;
}

int rol(int x, int n) {
  n &= 31;
  x = u32(x);
  if (n == 0) return x;
  return u32((x << n) | (x >> (32 - n)));
}

int rol8(int x, int n) {
  x &= 255;
  n &= 7;
  if (n == 0) return x;
  return ((x << n) | (x >> (8 - n))) & 255;
}

int _fold(List<int> data, int iv) {
  for (var i = 0; i < data.length; i++) {
    final x = data[i];
    iv = i.isEven
        ? u32(jsShrU(iv, 4) ^ iv ^ jsShl(iv, 6) ^ x)
        : u32(jsNot(jsShrU(iv, 7) ^ iv ^ (x | jsShl(iv, 12))));
  }
  return iv;
}

Uint8List _le32(int n) {
  final v = u32(n);
  return Uint8List.fromList([
    v & 255,
    (v >> 8) & 255,
    (v >> 16) & 255,
    (v >> 24) & 255,
  ]);
}

List<int> _be64(int n) => [
  (n >> 56) & 255,
  (n >> 48) & 255,
  (n >> 40) & 255,
  (n >> 32) & 255,
  (n >> 24) & 255,
  (n >> 16) & 255,
  (n >> 8) & 255,
  n & 255,
];

int _readU32BE(List<int> b, int o) =>
    (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];

int _readU32LE(List<int> b, int o) =>
    b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24);

void _writeU32BE(Uint8List b, int o, int n) {
  final v = u32(n);
  b[o] = (v >> 24) & 255;
  b[o + 1] = (v >> 16) & 255;
  b[o + 2] = (v >> 8) & 255;
  b[o + 3] = v & 255;
}

void _writeU32LE(Uint8List b, int o, int n) {
  final v = u32(n);
  b[o] = v & 255;
  b[o + 1] = (v >> 8) & 255;
  b[o + 2] = (v >> 16) & 255;
  b[o + 3] = (v >> 24) & 255;
}

_Pair _readPair(List<int> b, int o) =>
    _Pair(_readU32LE(b, o), _readU32LE(b, o + 4));

void _writePair(Uint8List b, int o, _Pair x) {
  _writeU32LE(b, o, x.lo);
  _writeU32LE(b, o + 4, x.hi);
}

_Pair _pairXor(_Pair a, _Pair b) => _Pair(u32(a.lo ^ b.lo), u32(a.hi ^ b.hi));

_Pair _pairAdd(_Pair a, _Pair b) {
  final lo = u32(a.lo + b.lo);
  final carry = lo < u32(a.lo) ? 1 : 0;
  return _Pair(lo, u32(a.hi + b.hi + carry));
}

_Pair _pairRotl(_Pair a, int n) {
  n &= 63;
  if (n == 0) return _Pair(a.lo, a.hi);
  if (n == 32) return _Pair(a.hi, a.lo);
  if (n < 32) {
    return _Pair(
      u32((a.lo << n) | (a.hi >> (32 - n))),
      u32((a.hi << n) | (a.lo >> (32 - n))),
    );
  }
  n -= 32;
  return _Pair(
    u32((a.hi << n) | (a.lo >> (32 - n))),
    u32((a.lo << n) | (a.hi >> (32 - n))),
  );
}

_Pair _pairRotr(_Pair a, int n) => _pairRotl(a, 64 - (n & 63));

void _varint(List<int> out, int n) {
  if (n < 0) throw ArgumentError('negative varint');
  while (n > 127) {
    out.add((n & 127) | 128);
    n >>= 7;
  }
  out.add(n & 127);
}

void _sint(List<int> out, int tag, int n) {
  _varint(out, tag * 8);
  _varint(out, n < 0 ? (-n) * 2 - 1 : n * 2);
}

void _blob(List<int> out, int tag, List<int> value) {
  if (value.isEmpty) return;
  _varint(out, tag * 8 + 2);
  _varint(out, value.length);
  out.addAll(value);
}

void _text(List<int> out, int tag, String value) =>
    _blob(out, tag, utf8.encode(value));

void _empty(List<int> out, int tag) {
  _varint(out, tag * 8 + 2);
  out.add(0);
}

double _f32(num value) {
  final list = Float32List(1)..[0] = value.toDouble();
  return list[0];
}

void _float32(List<int> out, int tag, double value) {
  _varint(out, tag * 8 + 5);
  final data = ByteData(4)..setFloat32(0, value, Endian.little);
  out.addAll(data.buffer.asUint8List());
}

Uint8List _concat(List<List<int>> parts) {
  final length = parts.fold<int>(0, (sum, part) => sum + part.length);
  final out = Uint8List(length);
  var at = 0;
  for (final part in parts) {
    out.setRange(at, at + part.length, part);
    at += part.length;
  }
  return out;
}

Uint8List _hexBytes(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

String _encodeQuery(String value, {required bool official}) {
  final encoded = Uri.encodeComponent(value);
  final pattern = official ? RegExp("[!'()]") : RegExp("[!'()*]");
  return encoded.replaceAllMapped(pattern, (match) {
    final unit = match.group(0)!.codeUnitAt(0);
    return '%${unit.toRadixString(16).toUpperCase()}';
  });
}

String _urlNonce(Random random) {
  final bytes = Uint8List.fromList(
    List.generate(18, (_) => random.nextInt(256)),
  );
  return base64Encode(
    bytes,
  ).replaceAll('+', '-').replaceAll('/', '_').replaceAll(RegExp(r'=+$'), '');
}
