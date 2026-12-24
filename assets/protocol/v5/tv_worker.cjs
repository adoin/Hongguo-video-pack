'use strict';
// Playback request signer. Cryptography lives in the GPL-3.0-only modules
// beside this file; this worker only selects the requested entry point.
const fs = require('fs');
const signer = require('./playback-v5-sign');

function officialQuery() {
  return {
    device_platform: 'android', os: 'android', ssmix: 'a', cdid: 'synthetic',
    channel: 'vivo_8662_64', aid: '8662', app_name: 'novelread',
    version_code: '74332', version_name: '7.4.3.32',
    manifest_version_code: '74332', update_version_code: '74332',
    resolution: '1920*1080', dpi: '280', device_type: 'PGT-AN10',
    device_brand: 'HONOR', language: 'zh', os_api: '31', os_version: '12',
    ac: 'wifi', host_abi: 'arm64-v8a', dragon_device_type: 'phone',
    pv_player: '74332', compliance_status: '0', need_personal_recommend: '1',
    player_so_load: '1', is_android_pad_screen: '0',
    rom_version: 'V417IR+release-keys', iid: '456', device_id: '123',
    klink_egdi: 'synthetic+egdi', video_id: '123', video_id_type: '0',
    device_level: '1', need_all_video_definition: '1', need_mp4_align: '0',
    use_os_player: '0', video_platform: '1024', source: '0', from_video_id: ''
  };
}

function selfTest(fixture) {
  const rows = JSON.parse(fs.readFileSync(fixture, 'utf8'));
  const values = officialQuery();
  const keys = Object.keys(values).concat(['_rticket']);
  for (const row of rows) {
    const tuned = signer.tuneKeys(values, Buffer.alloc(0), row.stamp, keys, true);
    const medusa = signer.medusa(values, row.ts, tuned.q, tuned.m,
      [0x80000000, 0x80000000, 0x80000000],
      { nonce: 'synthetic', started: 1800000000000, now: 1800000000000, launch: 110, pid: 11001 },
      true);
    if (tuned.query !== row.query || medusa !== row.medusa || signer.helios(row.ts, 0x80000000) !== row.helios) {
      throw new Error('synthetic v5 vector mismatch');
    }
  }
  return rows.length;
}

function headers(source) {
  const out = {};
  for (const key of Object.keys(source)) out[key] = String(source[key]);
  return out;
}

const input = JSON.parse(fs.readFileSync(0, 'utf8'));
if (input.mode === 'self-test') {
  const passed = selfTest(input.fixture);
  process.stdout.write(JSON.stringify({ passed }));
  process.exit(0);
}
if (input.mode === 'fixed') {
  const body = Buffer.from(String(input.body || ''), 'base64');
  const stamp = Number(input.stamp);
  const keys = input.keys || [
    'aid', 'app_name', 'version_code', 'version_name', 'manifest_version_code',
    'channel', 'device_platform', 'device_type', 'os_version', 'update_version_code',
    'iid', 'cdid', 'device_id', '_rticket'
  ];
  const official = !!input.official;
  const mydouyin = !!input.mydouyin;
  const tuned = signer.tuneKeys(input.values, body, stamp, keys, official, mydouyin);
  const ts = Math.floor(stamp / 1000) >>> 0;
  const words = input.words.map(function (n) { return n >>> 0; });
  const processState = {
    nonce: input.nonce,
    started: input.started,
    now: input.now,
    launch: input.launch,
    pid: input.pid,
    ppid: input.ppid,
    counter: input.counter
  };
  const constants = require('./playback-v5-constants.json');
  const medusaWords = mydouyin
    ? [words[0] & 0x7fffffff, words[1] & 0x7fffffff, words[2] & 0x7fffffff, words[3]]
    : words;
  const medusa = mydouyin
    ? signer.medusa(input.values, ts, tuned.q, tuned.m, medusaWords, processState, false, {
        key: Buffer.from(constants.key, 'hex'),
        magic: Buffer.from(constants.magic, 'hex'),
        flags: Buffer.alloc(8),
        message: signer.myDouyinProto
      })
    : signer.medusa(input.values, ts, tuned.q, tuned.m, words, processState, official);
  const helios = signer.helios(ts, words[3]);
  const signedHeaders = {
    'X-Khronos': String(ts),
    'X-Helios': helios,
    'X-Medusa': medusa
  };
  if (mydouyin) {
    signedHeaders['X-SS-STUB'] = (body.length ? require('crypto').createHash('md5').update(body).digest() : tuned.m)
      .toString('hex')
      .toUpperCase();
  } else if (!official || body.length) {
    signedHeaders['X-SS-STUB'] = tuned.m.toString('hex').toUpperCase();
  }
  process.stdout.write(JSON.stringify({ query: tuned.query, headers: headers(signedHeaders) }));
  process.exit(0);
}
const body = Buffer.from(String(input.body || ''), 'base64');
const stamp = Number(input.stamp);
if (!Number.isFinite(stamp)) throw new Error('invalid stamp');
const values = input.values;
if (!values || typeof values !== 'object' || Array.isArray(values)) throw new Error('invalid values');
let signed;
if (input.mode === 'official') signed = signer.signOfficial(values, body, stamp);
else if (input.mode === 'keys') signed = signer.signKeys(values, body, stamp, input.keys);
else if (input.mode === 'sign') signed = signer.sign(values, body, stamp);
else throw new Error('invalid mode');
process.stdout.write(JSON.stringify({ query: signed.query, headers: headers(signed.headers) }));
