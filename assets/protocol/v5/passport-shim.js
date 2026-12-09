'use strict';
// SM3 (GM/T 0004-2012) and the 32-bit branch mixer required by playback-v5-sign.js.
// The upstream passport-sign.js bundle is not redistributed; this file only
// supplies the two functions that GPL signer calls.
const crypto = require('crypto');
function rol32(x, n) {
  n &= 31;
  return ((x << n) | (x >>> (32 - n))) >>> 0;
}
function sm3(data) {
  const bitLength = data.length * 8;
  const chunks = [data, Buffer.from([0x80])];
  let padded = Buffer.concat(chunks);
  while (padded.length % 64 !== 56) padded = Buffer.concat([padded, Buffer.from([0])]);
  const tail = Buffer.alloc(8);
  tail.writeUInt32BE(Math.floor(bitLength / 0x100000000), 0);
  tail.writeUInt32BE(bitLength >>> 0, 4);
  padded = Buffer.concat([padded, tail]);
  let v = [0x7380166f, 0x4914b2b9, 0x172442d7, 0xda8a0600, 0xa96f30bc, 0x163138aa, 0xe38dee4d, 0xb0fb0e4e];
  const p0 = (x) => (x ^ rol32(x, 9) ^ rol32(x, 17)) >>> 0;
  const p1 = (x) => (x ^ rol32(x, 15) ^ rol32(x, 23)) >>> 0;
  for (let offset = 0; offset < padded.length; offset += 64) {
    const w = new Array(68), wp = new Array(64);
    for (let j = 0; j < 16; j++) w[j] = padded.readUInt32BE(offset + j * 4);
    for (let j = 16; j < 68; j++) {
      w[j] = (p1(w[j - 16] ^ w[j - 9] ^ rol32(w[j - 3], 15)) ^ rol32(w[j - 13], 7) ^ w[j - 6]) >>> 0;
    }
    for (let j = 0; j < 64; j++) wp[j] = (w[j] ^ w[j + 4]) >>> 0;
    let a = v[0], b = v[1], c = v[2], d = v[3], e = v[4], f = v[5], g = v[6], h = v[7];
    for (let j = 0; j < 64; j++) {
      const t = j < 16 ? 0x79cc4519 : 0x7a879d8a;
      const ff = j < 16 ? (a ^ b ^ c) : ((a & b) | (a & c) | (b & c));
      const gg = j < 16 ? (e ^ f ^ g) : ((e & f) | (~e & g));
      const ss1 = rol32((rol32(a, 12) + e + rol32(t, j)) >>> 0, 7);
      const ss2 = (ss1 ^ rol32(a, 12)) >>> 0;
      const tt1 = (ff + d + ss2 + wp[j]) >>> 0;
      const tt2 = (gg + h + ss1 + w[j]) >>> 0;
      d = c; c = rol32(b, 9); b = a; a = tt1; h = g; g = rol32(f, 19); f = e; e = p0(tt2);
    }
    v = [v[0] ^ a, v[1] ^ b, v[2] ^ c, v[3] ^ d, v[4] ^ e, v[5] ^ f, v[6] ^ g, v[7] ^ h].map((x) => x >>> 0);
  }
  const out = Buffer.alloc(32);
  for (let k = 0; k < 8; k++) out.writeUInt32BE(v[k], k * 4);
  return out;
}
function fold(data, iv) {
  for (let i = 0; i < data.length; i++) {
    const x = data[i];
    if ((i & 1) === 0) iv = (iv >>> 4) ^ iv ^ (iv << 6) ^ x;
    else iv = ~((iv >>> 7) ^ iv ^ (x | (iv << 12)));
    iv >>>= 0;
  }
  return iv >>> 0;
}
function le32(n) {
  const b = Buffer.alloc(4);
  b.writeUInt32LE(n >>> 0, 0);
  return b;
}
function branch(query, body, ts) {
  const q = sm3(Buffer.from(query));
  const m = body.length ? crypto.createHash('md5').update(body).digest() : Buffer.alloc(16);
  const iv = fold(le32(ts), fold(m, fold(q, 0x20230928)));
  return { iv, q, m };
}
module.exports = { sm3, branch };
