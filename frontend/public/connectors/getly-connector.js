#!/usr/bin/env node
/*
 * Get-ly on-site connector
 * ------------------------
 * Reads meters, SCADA/PLC tags and networked weighbridge indicators on your site network and sends the
 * values to Get-ly through a connected device's key. One file, no installs beyond Node.js 18 or newer.
 *
 *   node getly-connector.js                    run with getly-connector.json next to this file
 *   node getly-connector.js my-site.json       run with another config file
 *   node getly-connector.js --test             read every point once, print the values, send nothing
 *
 * What it can read
 *   modbus  Modbus TCP: power and energy meters, AMR concentrators, inverters, PLCs and SCADA gateways
 *           (function 3 holding or 4 input registers; uint16, int16, uint32, int32, float32, float64)
 *   dlms    DLMS/COSEM (IEC 62056) smart meters and data concentrators: TCP wrapper (port 4059) or HDLC
 *           (through a serial-to-Ethernet converter). Reads values by OBIS code, such as 1.0.1.8.0.255
 *           for import energy; Register scalers and units are applied for you. Security: none (public
 *           client), low (password) or high, encrypted or authenticated-only, with the meter's encryption
 *           and authentication keys and a system title:
 *             - HLS-GMAC (mechanism 5) on security suite 0, 1 (AES-128-GCM) or 2 (AES-256-GCM)
 *             - HLS-ECDSA (mechanism 7) on suite 1 (P-256, SHA-256) or 2 (P-384, SHA-384), with our
 *               private key and the meter's public key as PEM files next to the config
 *             - optional dedicated key ("dedicated_key": true): a fresh key per session, sent inside the
 *               ciphered InitiateRequest, that protects every message once both sides are proven
 *           Both sides prove themselves; every answer's tag, suite and the meter's counter are checked.
 *           The connector's own counter is saved next to the config (<config>.state.json) so it only
 *           goes up; set "invocation_counter" to start above a value the meter has already seen.
 *             - optional ECDH key agreement ("key_agreement": "one-pass" or "static", suites 1 and 2): after
 *               the association, every read is general-ciphering with a key agreed for that message
 *               (one-pass: our fresh ephemeral key, signed; static: both agreement keys and the transaction
 *               id), derived with the NIST SP 800-56A concatenation KDF. Needs our agreement private key and
 *               the meter's agreement public key as PEM files. The meter's answer, its ephemeral key
 *               signature and its system titles are all checked.
 *             - optional general-signing ("general_signing": true, needs ECDSA): after the association every
 *               read is also wrapped and signed with our certificate key, and the meter's answer must carry a
 *               valid meter signature (and the right system titles) before its content is even opened
 *           Not supported: the Ephemeral Unified Model, which is for changing a meter's keys (this connector
 *           never writes to a meter), and general-signing combined with key agreement in one message.
 *   text    A networked weighbridge indicator (or anything) that streams lines of text over TCP,
 *           such as "ST,GS,+0012340 kg". Sends the weight in kg when it is steady.
 *
 * It only reads. It never writes to a meter or PLC. Readings that can't be sent (no internet) are kept
 * in memory and sent when the connection comes back, up to 7 days (Get-ly refuses older readings).
 * Keep the config file private: it holds device keys.
 */
'use strict';
const crypto = require('crypto');
const fs = require('fs');
const net = require('net');
const path = require('path');

const INGEST = 'https://tgnlwebvbuppafytztym.supabase.co/rest/v1/rpc/ingest';
const PUBLIC_KEY = 'sb_publishable_HX_mW5uBrohGb8raMntkrQ_GXK3FXrm';
const MAX_PER_REQUEST = 100;
const MAX_AGE_MS = 7 * 24 * 3600 * 1000 - 3600 * 1000;
const MAX_QUEUE = 200000;

const args = process.argv.slice(2);
const testOnly = args.includes('--test');
const configPath = path.resolve(args.find((a) => !a.startsWith('--')) || path.join(__dirname, 'getly-connector.json'));

function log(...m) { console.log(new Date().toISOString(), ...m); }
function fail(msg) { console.error(msg); process.exit(1); }

if (!fs.existsSync(configPath)) {
  fs.writeFileSync(configPath, JSON.stringify(EXAMPLE(), null, 2));
  fail(`No config found, so an example was written to ${configPath}.\nFill in your device keys and meter addresses, then run this again (try --test first).`);
}
let config;
try { config = JSON.parse(fs.readFileSync(configPath, 'utf8')); } catch (e) { fail(`Can't read ${configPath}: ${e.message}`); }

// ---------------------------------------------------------------- check the config
const sources = Array.isArray(config.sources) ? config.sources : [];
if (!sources.length) fail('The config has no "sources". See the example at the top of this file.');
for (const [i, s] of sources.entries()) {
  const where = `sources[${i}] (${s.name || s.host || 'unnamed'})`;
  if (!/^iotk_[0-9a-f]{48}$/.test(s.device_key || '') && !testOnly) fail(`${where}: device_key must be the key from Get-ly → Devices (starts iotk_).`);
  if (!s.host) fail(`${where}: host is missing.`);
  if (s.type === 'modbus') {
    if (!Array.isArray(s.points) || !s.points.length) fail(`${where}: add at least one point.`);
    for (const p of s.points) {
      if (!/^[a-z][a-z0-9_.-]{0,39}$/.test(String(p.metric || '').toLowerCase())) fail(`${where}: metric "${p.metric}" must be a short name like energy_kwh.`);
      if (!Number.isInteger(p.address)) fail(`${where}: point ${p.metric} needs a whole-number address.`);
    }
  } else if (s.type === 'dlms') {
    if (!Array.isArray(s.points) || !s.points.length) fail(`${where}: add at least one point.`);
    if (s.transport && !['wrapper', 'hdlc'].includes(s.transport)) fail(`${where}: transport must be "wrapper" or "hdlc".`);
    if (s.security && !['none', 'low', 'high'].includes(s.security)) fail(`${where}: security must be "none", "low" or "high".`);
    if (s.security === 'low' && !s.password) fail(`${where}: low security needs the meter password.`);
    if (s.security === 'high') {
      const suite = Number(s.security_suite ?? (s.authentication === 'ecdsa' ? 1 : 0));
      if (![0, 1, 2].includes(suite)) fail(`${where}: security_suite must be 0, 1 or 2.`);
      if (s.authentication && !['gmac', 'ecdsa'].includes(s.authentication)) fail(`${where}: authentication must be "gmac" or "ecdsa".`);
      if (s.authentication === 'ecdsa' && suite === 0) fail(`${where}: ECDSA needs security_suite 1 (P-256) or 2 (P-384).`);
      const hexLen = suite === 2 ? 64 : 32;
      for (const k of ['encryption_key', 'authentication_key']) {
        if (!new RegExp(`^[0-9a-fA-F]{${hexLen}}$`).test(String(s[k] || '').replace(/\s/g, ''))) fail(`${where}: ${k} must be the meter's ${hexLen / 2}-byte key as ${hexLen} hex characters (security suite ${suite}).`);
      }
      try { systemTitle(s.system_title); } catch (e) { fail(`${where}: ${e.message}`); }
      if (s.ciphering && !['encrypted', 'authenticated'].includes(s.ciphering)) fail(`${where}: ciphering must be "encrypted" or "authenticated".`);
      if (s.general_signing !== undefined && typeof s.general_signing !== 'boolean') fail(`${where}: general_signing must be true or false.`);
      if (s.general_signing) {
        if (s.authentication !== 'ecdsa') fail(`${where}: general-signing signs with our certificate key, so it needs authentication "ecdsa" and its key files.`);
        if (s.key_agreement) fail(`${where}: choose general-signing or key agreement, not both.`);
      }
      if (s.key_agreement) {
        if (!['one-pass', 'static'].includes(s.key_agreement)) fail(`${where}: key_agreement must be "one-pass" or "static".`);
        if (suite === 0) fail(`${where}: key agreement needs security_suite 1 or 2.`);
        if (s.key_agreement === 'one-pass' && s.authentication !== 'ecdsa') fail(`${where}: one-pass key agreement signs its ephemeral keys, so it needs authentication "ecdsa" and its key files.`);
        for (const k of ['client_agreement_key_file', 'meter_agreement_public_key_file']) {
          if (!s[k]) fail(`${where}: key agreement needs ${k} (a PEM file next to the config).`);
          try { s[`_${k}`] = loadKey(s[k], k.startsWith('client'), suite); } catch (e) { fail(`${where}: ${k}: ${e.message}`); }
        }
      }
      if (s.authentication === 'ecdsa') {
        for (const k of ['client_private_key_file', 'meter_public_key_file']) {
          if (!s[k]) fail(`${where}: ECDSA needs ${k} (a PEM file next to the config).`);
          try { s[`_${k}`] = loadKey(s[k], k.startsWith('client'), suite); } catch (e) { fail(`${where}: ${k}: ${e.message}`); }
        }
      }
    }
    for (const p of s.points) {
      if (!/^[a-z][a-z0-9_.-]{0,39}$/.test(String(p.metric || '').toLowerCase())) fail(`${where}: metric "${p.metric}" must be a short name like energy_kwh.`);
      try { obisBytes(p.obis); } catch (e) { fail(`${where}: point ${p.metric}: ${e.message}`); }
    }
  } else if (s.type === 'text') {
    if (!s.port) fail(`${where}: port is missing.`);
  } else fail(`${where}: type must be "modbus", "dlms" or "text".`);
}

// ---------------------------------------------------------------- Modbus TCP (read only)
const WORDS = { uint16: 1, int16: 1, uint32: 2, int32: 2, float32: 2, float64: 4 };
let tid = 0;

function modbusRead(host, port, unitId, fn, address, count, timeoutMs = 5000) {
  return new Promise((resolve, reject) => {
    const sock = net.createConnection({ host, port });
    const id = (tid = (tid + 1) & 0xffff);
    const req = Buffer.alloc(12);
    req.writeUInt16BE(id, 0); req.writeUInt16BE(0, 2); req.writeUInt16BE(6, 4);
    req.writeUInt8(unitId, 6); req.writeUInt8(fn, 7); req.writeUInt16BE(address, 8); req.writeUInt16BE(count, 10);
    let buf = Buffer.alloc(0);
    const done = (err, val) => { clearTimeout(timer); sock.destroy(); err ? reject(err) : resolve(val); };
    const timer = setTimeout(() => done(new Error(`no answer from ${host}:${port} in ${timeoutMs / 1000}s`)), timeoutMs);
    sock.on('connect', () => sock.write(req));
    sock.on('error', (e) => done(e));
    sock.on('data', (chunk) => {
      buf = Buffer.concat([buf, chunk]);
      if (buf.length < 9) return;
      const len = buf.readUInt16BE(4);
      if (buf.length < 6 + len) return;
      if (buf.readUInt16BE(0) !== id) return done(new Error('answer did not match the question'));
      const code = buf.readUInt8(7);
      if (code & 0x80) {
        const ex = buf.readUInt8(8);
        const why = { 1: 'function not supported', 2: 'address not available', 3: 'value not allowed', 4: 'device failure', 11: 'gateway target did not respond' }[ex] || `code ${ex}`;
        return done(new Error(`device refused: ${why}`));
      }
      const bytes = buf.readUInt8(8);
      done(null, buf.subarray(9, 9 + bytes));
    });
  });
}

function decode(data, type, wordOrder) {
  // Modbus is big-endian within a word; some devices put the low word first ("little" word order).
  let b = Buffer.from(data);
  if (wordOrder === 'little' && b.length > 2) {
    const words = [];
    for (let i = 0; i < b.length; i += 2) words.push(b.subarray(i, i + 2));
    b = Buffer.concat(words.reverse());
  }
  switch (type) {
    case 'uint16': return b.readUInt16BE(0);
    case 'int16': return b.readInt16BE(0);
    case 'uint32': return b.readUInt32BE(0);
    case 'int32': return b.readInt32BE(0);
    case 'float32': return b.readFloatBE(0);
    case 'float64': return b.readDoubleBE(0);
    default: throw new Error(`unknown type ${type}`);
  }
}

async function readModbus(s) {
  const out = [];
  for (const p of s.points) {
    const type = p.type || 'float32';
    if (!WORDS[type]) { log(`! ${s.name || s.host} ${p.metric}: unknown type ${type}`); continue; }
    try {
      const data = await modbusRead(s.host, s.port || 502, s.unit_id ?? 1, p.function === 4 || p.function === 'input' ? 4 : 3, p.address, WORDS[type], s.timeout_ms || 5000);
      const value = decode(data, type, p.word_order || s.word_order) * (p.scale ?? 1);
      if (!Number.isFinite(value)) throw new Error('not a number');
      out.push({ metric: String(p.metric).toLowerCase(), value: Math.round(value * 1e6) / 1e6, unit: p.unit || undefined, ts: new Date().toISOString() });
    } catch (e) { log(`! ${s.name || s.host} ${p.metric}: ${e.message}`); }
  }
  return out;
}

// ---------------------------------------------------------------- DLMS/COSEM (read only)
// Logical-name referencing, GET.request-normal, no ciphering. Frames match the Gurux reference client.
function obisBytes(obis) {
  const parts = String(obis || '').trim().split(/[.:\-*]/).map(Number);
  if (parts.length === 5) parts.push(255);
  if (parts.length !== 6 || parts.some((n) => !Number.isInteger(n) || n < 0 || n > 255)) throw new Error(`OBIS code "${obis}" should look like 1.0.1.8.0.255`);
  return Buffer.from(parts);
}

function aarqApdu(security, password) {
  const ctx = Buffer.from('a109060760857405080101', 'hex'); // application context: LN, no ciphering
  const initiate = Buffer.from('be10040e01000000065f1f0400401e5dffff', 'hex'); // xDLMS InitiateRequest
  let body;
  if (security === 'low') {
    const pw = Buffer.from(String(password), 'latin1');
    body = Buffer.concat([ctx, Buffer.from('8a0207808b0760857405080201', 'hex'),
      Buffer.from([0xac, pw.length + 2, 0x80, pw.length]), pw, initiate]);
  } else body = Buffer.concat([ctx, initiate]);
  return Buffer.concat([Buffer.from([0x60, body.length]), body]);
}

function getApdu(classId, obis, attribute) {
  const b = Buffer.alloc(13);
  b.writeUInt8(0xc0, 0); b.writeUInt8(0x01, 1); b.writeUInt8(0xc1, 2); b.writeUInt16BE(classId, 3);
  obisBytes(obis).copy(b, 5); b.writeUInt8(attribute, 11); b.writeUInt8(0, 12);
  return b;
}

// ---- High-level security (HLS mechanism 5, GMAC) with security suite 0 (AES-128-GCM, 12-byte tags).
// Messages are glo-ciphered: tag | length | security control | invocation counter | ciphertext | auth tag,
// IV = sender's system title + counter, signed data = security control + authentication key (+ challenge).
const SC_ENCRYPTED = 0x30, SC_AUTHENTICATED = 0x10;
const GLO = { 0x01: 0x21, 0xc0: 0xc8, 0xc3: 0xcb }; // initiate, get, action requests -> glo- tags
const DED = { 0xc0: 0xd0, 0xc3: 0xd3 };              // get, action requests -> ded- tags (dedicated key)
function systemTitle(v) {
  const s = String(v || '');
  if (/^[0-9a-fA-F]{16}$/.test(s)) return Buffer.from(s, 'hex');
  if (s.length === 8) return Buffer.from(s, 'latin1');
  throw new Error('system_title must be 8 characters (like GLY00001) or 16 hex characters');
}
function hexKey(v) { return Buffer.from(String(v).replace(/\s/g, ''), 'hex'); }
// ECDSA keys: PEM files (path relative to the config). Suite 1 uses P-256, suite 2 uses P-384.
function loadKey(file, isPrivate, suite) {
  const text = fs.readFileSync(path.resolve(path.dirname(configPath), file), 'utf8');
  const key = isPrivate ? crypto.createPrivateKey(text) : crypto.createPublicKey(text);
  const curve = key.asymmetricKeyDetails?.namedCurve;
  const want = suite === 2 ? 'secp384r1' : 'prime256v1';
  if (key.asymmetricKeyType !== 'ec' || curve !== want) throw new Error(`must be an EC ${suite === 2 ? 'P-384' : 'P-256'} key for security suite ${suite} (this one is ${key.asymmetricKeyType} ${curve || ''})`);
  return key;
}
function berLength(n) { return n < 0x80 ? Buffer.from([n]) : n < 0x100 ? Buffer.from([0x81, n]) : Buffer.from([0x82, n >> 8, n & 0xff]); }
function readBerLength(b, o) { const f = b[o]; if (f < 0x80) return [f, o + 1]; const k = f & 0x7f; return [b.readUIntBE(o + 1, k), o + 1 + k]; }
// Suite 0 and 1 use AES-128-GCM, suite 2 AES-256-GCM; the algorithm follows the key length.
const gcmAlg = (key) => (key.length === 32 ? 'aes-256-gcm' : 'aes-128-gcm');
function gcmTag(key, iv, aad, plain) {
  const c = crypto.createCipheriv(gcmAlg(key), key, iv, { authTagLength: 12 });
  c.setAAD(aad);
  const ct = Buffer.concat([c.update(plain), c.final()]);
  return { ct, tag: c.getAuthTag() };
}
// key: the global encryption key, or the dedicated key once the association is up
function cipher(sec, tag, plain, key = sec.ek) {
  const ic = Buffer.alloc(4); ic.writeUInt32BE(sec.nextCounter() >>> 0);
  const iv = Buffer.concat([sec.title, ic]);
  const body = (sec.sc & 0x20) !== 0
    ? (({ ct, tag: t }) => Buffer.concat([ct, t]))(gcmTag(key, iv, Buffer.concat([Buffer.from([sec.sc]), sec.ak]), plain))
    : Buffer.concat([plain, gcmTag(key, iv, Buffer.concat([Buffer.from([sec.sc]), sec.ak, plain]), Buffer.alloc(0)).tag]);
  const content = Buffer.concat([Buffer.from([sec.sc]), ic, body]);
  return Buffer.concat([Buffer.from([tag]), berLength(content.length), content]);
}
function decipher(sec, apdu, key = sec.ek) {
  const [len, start] = readBerLength(apdu, 1);
  const content = apdu.subarray(start, start + len);
  const sc = content[0], ic = content.readUInt32BE(1), rest = content.subarray(5);
  if ((sc & 0x0f) !== sec.suite) throw new Error(`the meter answered with security suite ${sc & 0x0f}, not ${sec.suite}`);
  if (sec.lastMeterCounter != null && ic <= sec.lastMeterCounter) throw new Error('the meter sent an old message counter (possible replay); stopped');
  sec.lastMeterCounter = ic;
  if (!sec.meterTitle) throw new Error('the meter did not send its system title');
  const iv = Buffer.concat([sec.meterTitle, content.subarray(1, 5)]);
  const tag = rest.subarray(rest.length - 12), data = rest.subarray(0, rest.length - 12);
  const d = crypto.createDecipheriv(gcmAlg(key), key, iv, { authTagLength: 12 });
  if ((sc & 0x20) !== 0) {
    d.setAAD(Buffer.concat([Buffer.from([sc]), sec.ak])); d.setAuthTag(tag);
    try { return Buffer.concat([d.update(data), d.final()]); } catch { throw new Error('the meter\'s answer failed its security check (check the encryption and authentication keys)'); }
  }
  d.setAAD(Buffer.concat([Buffer.from([sc]), sec.ak, data])); d.setAuthTag(tag);
  try { d.final(); } catch { throw new Error('the meter\'s answer failed its security check (check the authentication key)'); }
  return data;
}
// f(challenge) for HLS-GMAC pass 3 and 4: (0x10 | suite) + counter + GMAC over ((0x10 | suite) | AK | challenge),
// always with the global encryption key
function hlsProof(key, ak, title, counter, challenge, suite = 0) {
  const sc = SC_AUTHENTICATED | suite;
  const ic = Buffer.alloc(4); ic.writeUInt32BE(counter >>> 0);
  const { tag } = gcmTag(key, Buffer.concat([title, ic]), Buffer.concat([Buffer.from([sc]), ak, challenge]), Buffer.alloc(0));
  return Buffer.concat([Buffer.from([sc]), ic, tag]);
}
// HLS-ECDSA (mechanism 7): raw r||s signature, SHA-256 on P-256 (suite 1) or SHA-384 on P-384 (suite 2).
// We sign our title | meter title | meter challenge | our challenge; the meter signs the mirror order.
const ecdsaHash = (suite) => (suite === 2 ? 'sha384' : 'sha256');
function ecdsaSign(sec, meterChallenge) {
  return crypto.sign(ecdsaHash(sec.suite), Buffer.concat([sec.title, sec.meterTitle, meterChallenge, sec.challenge]), { key: sec.privateKey, dsaEncoding: 'ieee-p1363' });
}
function ecdsaVerify(sec, meterChallenge, signature) {
  return crypto.verify(ecdsaHash(sec.suite), Buffer.concat([sec.meterTitle, sec.title, sec.challenge, meterChallenge]), { key: sec.meterPublicKey, dsaEncoding: 'ieee-p1363' }, signature);
}
// ---- ECDH key agreement in general-ciphering (Green Book, security suites 1 and 2), read requests only.
// One-pass Diffie-Hellman C(1e,1s): a fresh ephemeral key pair per message; Z = ECDH(ephemeral, other side's
// static agreement key); the ephemeral public key travels with our signature over (key-id | x | y).
// Static unified model C(0e,2s): Z = ECDH(our static agreement key, theirs); the transaction id makes each key unique.
// Key = NIST SP 800-56A concatenation KDF: Hash(00000001 | Z | AlgorithmID | PartyUInfo | PartyVInfo), cut to the
// AES key size. AlgorithmID = 60 85 74 05 08 03 00 (AES-GCM-128) / 01 (AES-GCM-256).
const KA_ONE_PASS = 1, KA_STATIC = 2;
function kdf(suite, z, senderTitle, partyV) {
  const algorithmId = Buffer.from([0x60, 0x85, 0x74, 0x05, 0x08, 0x03, suite === 2 ? 1 : 0]);
  const h = crypto.createHash(suite === 2 ? 'sha384' : 'sha256').update(Buffer.concat([Buffer.from([0, 0, 0, 1]), z, algorithmId, senderTitle, partyV])).digest();
  return h.subarray(0, suite === 2 ? 32 : 16);
}
const ecRaw = (key) => { const j = key.export({ format: 'jwk' }); return Buffer.concat([Buffer.from(j.x, 'base64url'), Buffer.from(j.y, 'base64url')]); };
function ecFromRaw(raw, suite) {
  const n = raw.length / 2;
  return crypto.createPublicKey({ key: { kty: 'EC', crv: suite === 2 ? 'P-384' : 'P-256', x: raw.subarray(0, n).toString('base64url'), y: raw.subarray(n).toString('base64url') }, format: 'jwk' });
}
function ecdh(privateKey, publicKey) { return crypto.diffieHellman({ privateKey, publicKey }); }
function txidLv(txid) { return Buffer.concat([Buffer.from([txid.length]), txid]); }
function generalCipher(sec, plain) {
  const scheme = sec.keyAgreement;
  const txid = Buffer.alloc(8); txid.writeBigUInt64BE(BigInt(sec.nextCounter()));
  let z, partyV, keyData;
  if (scheme === KA_ONE_PASS) {
    const eph = crypto.generateKeyPairSync('ec', { namedCurve: sec.suite === 2 ? 'secp384r1' : 'prime256v1' });
    const ephRaw = ecRaw(eph.publicKey);
    const sig = crypto.sign(ecdsaHash(sec.suite), Buffer.concat([Buffer.from([scheme]), ephRaw]), { key: sec.privateKey, dsaEncoding: 'ieee-p1363' });
    z = ecdh(eph.privateKey, sec.meterAgreementKey); partyV = sec.meterTitle; keyData = Buffer.concat([ephRaw, sig]);
  } else {
    z = ecdh(sec.agreementKey, sec.meterAgreementKey); partyV = Buffer.concat([txidLv(txid), sec.meterTitle]); keyData = Buffer.alloc(0);
  }
  const key = kdf(sec.suite, z, sec.title, partyV);
  const content = cipher(sec, 0x00, plain, key).subarray(1); // length | SC | IC | ciphertext | tag
  return Buffer.concat([Buffer.from([0xdd]), txidLv(txid), Buffer.from([8]), sec.title, Buffer.from([8]), sec.meterTitle, Buffer.from([0, 0]),
    Buffer.from([0x01, 0x02, 0x01, scheme]), berLength(keyData.length), keyData, content]);
}
function generalDecipher(sec, apdu) {
  if (apdu[0] !== 0xdd) throw new Error(`expected a general-ciphering answer, got 0x${apdu[0].toString(16)}`);
  let o = 1;
  const take = () => { const [n, s] = readBerLength(apdu, o); o = s + n; return apdu.subarray(s, s + n); };
  const txid = take(), from = take(), to = take(); take(); take(); // date-time, other-information
  if (!from.equals(sec.meterTitle) || !to.equals(sec.title)) throw new Error('the answer is not from this meter to us (system titles do not match); stopped');
  if (apdu[o] !== 0x01 || apdu[o + 1] !== 0x02) throw new Error('the meter answered without agreed-key information');
  const scheme = apdu[o + 3]; o += 4;
  if (scheme !== sec.keyAgreement) throw new Error(`the meter answered with key agreement ${scheme}, not ${sec.keyAgreement}`);
  const keyData = take();
  let z, partyV;
  if (scheme === KA_ONE_PASS) {
    const n = keyData.length / 2, ephRaw = keyData.subarray(0, n), sig = keyData.subarray(n);
    if (!crypto.verify(ecdsaHash(sec.suite), Buffer.concat([Buffer.from([scheme]), ephRaw]), { key: sec.meterPublicKey, dsaEncoding: 'ieee-p1363' }, sig)) {
      throw new Error('the meter\'s ephemeral key is not signed by the meter; stopped');
    }
    z = ecdh(sec.agreementKey, ecFromRaw(ephRaw, sec.suite)); partyV = sec.title;
  } else {
    z = ecdh(sec.agreementKey, sec.meterAgreementKey); partyV = Buffer.concat([txidLv(txid), sec.title]);
  }
  const key = kdf(sec.suite, z, sec.meterTitle, partyV);
  return decipher(sec, Buffer.concat([Buffer.from([0x00]), apdu.subarray(o)]), key);
}
// ---- General-signing (suites 1 and 2): the (ciphered) APDU is wrapped and signed by the sender with ECDSA.
// DF | transaction-id | originator | recipient | date-time | other-information | content | signature.
// The signature covers everything after the tag up to the content, then the content itself (not its length).
function generalSign(sec, content) {
  const txid = Buffer.alloc(8); txid.writeBigUInt64BE(BigInt(sec.nextCounter()));
  const header = Buffer.concat([txidLv(txid), Buffer.from([8]), sec.title, Buffer.from([8]), sec.meterTitle, Buffer.from([0, 0])]);
  const sig = crypto.sign(ecdsaHash(sec.suite), Buffer.concat([header, content]), { key: sec.privateKey, dsaEncoding: 'ieee-p1363' });
  return Buffer.concat([Buffer.from([0xdf]), header, berLength(content.length), content, berLength(sig.length), sig]);
}
function generalVerify(sec, apdu) {
  if (apdu[0] !== 0xdf) throw new Error(`expected a signed answer, got 0x${apdu[0].toString(16)}; stopped`);
  let o = 1;
  const take = () => { const [n, s] = readBerLength(apdu, o); o = s + n; return apdu.subarray(s, s + n); };
  take(); const from = take(), to = take(); take(); take();
  const headerEnd = o; const content = take(); const sig = take();
  if (!from.equals(sec.meterTitle) || !to.equals(sec.title)) throw new Error('the signed answer is not from this meter to us (system titles do not match); stopped');
  const signed = Buffer.concat([apdu.subarray(1, headerEnd), content]);
  if (!crypto.verify(ecdsaHash(sec.suite), signed, { key: sec.meterPublicKey, dsaEncoding: 'ieee-p1363' }, sig)) throw new Error('the meter\'s signature on its answer is wrong (forged or changed on the way); stopped');
  return content;
}
function aarqHighApdu(sec) {
  // InitiateRequest; with a dedicated key it carries the key (only ever inside the ciphered message)
  const plain = sec.dedicatedKey
    ? Buffer.concat([Buffer.from([0x01, 0x01, sec.dedicatedKey.length]), sec.dedicatedKey, Buffer.from('0000065f1f0400401e5dffff', 'hex')])
    : Buffer.from('01000000065f1f0400401e5dffff', 'hex');
  const initiate = cipher(sec, 0x21, plain);
  const body = Buffer.concat([
    Buffer.from('a109060760857405080103', 'hex'),                 // LN with ciphering
    Buffer.from([0xa6, sec.title.length + 2, 0x04, sec.title.length]), sec.title, // calling AP title
    Buffer.from('8a0207808b07608574050802', 'hex'), Buffer.from([sec.ecdsa ? 7 : 5]), // HLS mechanism 5 (GMAC) or 7 (ECDSA)
    Buffer.from([0xac, sec.challenge.length + 2, 0x80, sec.challenge.length]), sec.challenge,
    Buffer.from([0xbe]), berLength(initiate.length + 2), Buffer.from([0x04]), berLength(initiate.length), initiate
  ]);
  return Buffer.concat([Buffer.from([0x60]), berLength(body.length), body]);
}
// Pulls the meter's system title, its challenge and the ciphered InitiateResponse out of an AARE
function aareParts(apdu) {
  const out = {};
  let [total, i] = readBerLength(apdu, 1); const end = i + total;
  while (i < end) {
    const tag = apdu[i]; const [len, v] = readBerLength(apdu, i + 1); const val = apdu.subarray(v, v + len);
    if (tag === 0xa4) out.title = val.subarray(2, 2 + val[1]);
    if (tag === 0xaa) out.challenge = val.subarray(2, 2 + val[1]);
    if (tag === 0xbe) { const [l2, s2] = readBerLength(val, 1); out.user = val.subarray(s2, s2 + l2); }
    i = v + len;
  }
  return out;
}

// A-ASSOCIATE response: returns null when accepted, or why not.
function aareProblem(apdu, high) {
  if (apdu[0] !== 0x61) return `unexpected answer (0x${apdu[0].toString(16)}) to the association request`;
  let [total, i] = readBerLength(apdu, 1); const end = i + total;
  let result = 0, diag = null;
  while (i < end) {
    const tag = apdu[i]; const [len, v] = readBerLength(apdu, i + 1); const val = apdu.subarray(v, v + len);
    if (tag === 0xa2) result = val[2];
    if (tag === 0xa3) diag = val[val.length - 1];
    i = v + len;
  }
  if (result === 0) return null;
  if (diag === 13) return high ? 'the meter refused the keys or system title' : 'the meter refused the password';
  if (diag === 11) return 'the meter does not support this security level';
  return `the meter refused the association (result ${result}${diag != null ? `, reason ${diag}` : ''})`;
}

const DATA_ERRORS = { 1: 'hardware fault', 2: 'temporary failure', 3: 'read denied', 4: 'object not on this meter', 9: 'object class mismatch', 11: 'object unavailable', 12: 'type unmatched', 13: 'scope of access violated', 250: 'other reason' };

// Decodes one A-XDR value; returns [value, nextOffset]
function axdr(b, o) {
  const t = b[o++];
  switch (t) {
    case 0x00: return [null, o];
    case 0x03: return [b[o] !== 0, o + 1];
    case 0x05: return [b.readInt32BE(o), o + 4];
    case 0x06: return [b.readUInt32BE(o), o + 4];
    case 0x0f: return [b.readInt8(o), o + 1];
    case 0x10: return [b.readInt16BE(o), o + 2];
    case 0x11: return [b.readUInt8(o), o + 1];
    case 0x12: return [b.readUInt16BE(o), o + 2];
    case 0x14: return [Number(b.readBigInt64BE(o)), o + 8];
    case 0x15: return [Number(b.readBigUInt64BE(o)), o + 8];
    case 0x16: return [b.readUInt8(o), o + 1];
    case 0x17: return [b.readFloatBE(o), o + 4];
    case 0x18: return [b.readDoubleBE(o), o + 8];
    case 0x09: case 0x0a: case 0x0c: { let n = b[o++]; if (n & 0x80) { const k = n & 0x7f; n = b.readUIntBE(o, k); o += k; } return [t === 0x0a ? b.toString('latin1', o, o + n) : b.subarray(o, o + n), o + n]; }
    case 0x01: case 0x02: {
      let n = b[o++]; if (n & 0x80) { const k = n & 0x7f; n = b.readUIntBE(o, k); o += k; }
      const items = []; for (let i = 0; i < n; i++) { const [v, next] = axdr(b, o); items.push(v); o = next; }
      return [items, o];
    }
    default: throw new Error(`value type 0x${t.toString(16)} is not supported`);
  }
}

function getResult(apdu) {
  if (apdu[0] === 0xd8) throw new Error('the meter rejected the request (exception response)');
  if (apdu[0] !== 0xc4 || apdu[1] !== 0x01) throw new Error(`unexpected answer 0x${apdu[0].toString(16)}${apdu[1] === 0x02 ? ' (long value in blocks is not supported yet)' : ''}`);
  if (apdu[3] !== 0) throw new Error(DATA_ERRORS[apdu[4]] || `meter error ${apdu[4]}`);
  return axdr(apdu, 4)[0];
}

// CRC-16/X-25, as HDLC uses for the header (HCS) and frame (FCS) checks
function crc16(buf) {
  let crc = 0xffff;
  for (const byte of buf) { crc ^= byte; for (let i = 0; i < 8; i++) crc = crc & 1 ? (crc >>> 1) ^ 0x8408 : crc >>> 1; }
  return (crc ^ 0xffff) & 0xffff;
}
function hdlcAddress(v) {
  if (v < 0x80) return Buffer.from([(v << 1) | 1]);
  if (v < 0x4000) return Buffer.from([((v >> 7) & 0x7f) << 1, ((v & 0x7f) << 1) | 1]);
  return Buffer.from([((v >> 21) & 0x7f) << 1, ((v >> 14) & 0x7f) << 1, ((v >> 7) & 0x7f) << 1, ((v & 0x7f) << 1) | 1]);
}
function hdlcFrame(dest, src, control, info) {
  const head = Buffer.concat([Buffer.alloc(2), dest, src, Buffer.from([control])]);
  const total = head.length + 2 + (info ? info.length + 2 : 0);
  head.writeUInt16BE(0xa000 | total, 0);
  const hcs = Buffer.alloc(2); hcs.writeUInt16LE(crc16(head), 0);
  let body = Buffer.concat([head, hcs]);
  if (info) { const fcs = Buffer.alloc(2); body = Buffer.concat([body, info]); fcs.writeUInt16LE(crc16(body), 0); body = Buffer.concat([body, fcs]); }
  return Buffer.concat([Buffer.from([0x7e]), body, Buffer.from([0x7e])]);
}

class DlmsSession {
  constructor(s) {
    this.s = s;
    this.transport = s.transport || 'wrapper';
    this.client = Number(s.client_address ?? (s.security === 'high' ? 1 : s.security === 'low' ? 17 : 16));
    this.logical = Number(s.logical_address ?? 1);
    this.physical = Number(s.physical_address ?? 17);
    this.timeout = s.timeout_ms || 8000;
    this.buf = Buffer.alloc(0); this.waiter = null; this.ns = 0; this.nr = 0;
    if (s.security === 'high') {
      const counterKey = `${s.host}:${s.port || ''}:${this.client}:${s.system_title}`;
      const suite = Number(s.security_suite ?? (s.authentication === 'ecdsa' ? 1 : 0));
      const ek = hexKey(s.encryption_key);
      this.sec = {
        suite, title: systemTitle(s.system_title), ek, ak: hexKey(s.authentication_key),
        sc: (s.ciphering === 'authenticated' ? SC_AUTHENTICATED : SC_ENCRYPTED) | suite,
        challenge: s.test_challenge ? Buffer.from(s.test_challenge, 'hex') : crypto.randomBytes(16),
        // A fresh key for this session only, sent inside the ciphered InitiateRequest
        dedicatedKey: s.dedicated_key ? (s.test_dedicated_key ? Buffer.from(s.test_dedicated_key, 'hex') : crypto.randomBytes(ek.length)) : null,
        ecdsa: s.authentication === 'ecdsa', privateKey: s._client_private_key_file, meterPublicKey: s._meter_public_key_file,
        keyAgreement: s.key_agreement === 'one-pass' ? KA_ONE_PASS : s.key_agreement === 'static' ? KA_STATIC : 0,
        generalSigning: s.general_signing === true,
        agreementKey: s._client_agreement_key_file, meterAgreementKey: s._meter_agreement_public_key_file,
        nextCounter: () => counters.next(counterKey, s.invocation_counter)
      };
    }
  }
  open() {
    return new Promise((resolve, reject) => {
      this.sock = net.createConnection({ host: this.s.host, port: this.s.port || (this.transport === 'hdlc' ? 4060 : 4059) });
      this.sock.once('connect', resolve);
      this.sock.on('error', (e) => { if (this.waiter) this.waiter.reject(e); else reject(e); });
      this.sock.on('data', (d) => { this.buf = Buffer.concat([this.buf, d]); this.pump(); });
    });
  }
  close() { try { if (this.transport === 'hdlc' && this.sock.writable) this.sock.write(this.frame(0x53)); } catch { /* closing anyway */ } this.sock?.destroy(); }
  frame(control, info) {
    const server = this.physical < 0x80 && this.logical < 0x80 ? (this.logical << 7) | this.physical : (this.logical << 14) | this.physical;
    return hdlcFrame(hdlcAddress(server), hdlcAddress(this.client), control, info);
  }
  // Waits for one complete transport unit: a wrapper PDU, or an HDLC frame
  next() {
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => { this.waiter = null; reject(new Error(`no answer from ${this.s.host} in ${this.timeout / 1000}s`)); }, this.timeout);
      this.waiter = { resolve: (v) => { clearTimeout(timer); resolve(v); }, reject: (e) => { clearTimeout(timer); reject(e); } };
      this.pump();
    });
  }
  pump() {
    if (!this.waiter) return;
    if (this.transport === 'wrapper') {
      if (this.buf.length < 8) return;
      const len = this.buf.readUInt16BE(6);
      if (this.buf.length < 8 + len) return;
      const apdu = this.buf.subarray(8, 8 + len); this.buf = this.buf.subarray(8 + len);
      const w = this.waiter; this.waiter = null; w.resolve(apdu);
    } else {
      const start = this.buf.indexOf(0x7e);
      if (start < 0) { this.buf = Buffer.alloc(0); return; }
      if (start > 0) this.buf = this.buf.subarray(start);
      if (this.buf.length < 3) return;
      const len = this.buf.readUInt16BE(1) & 0x07ff;
      if (this.buf.length < len + 2) return;
      const frame = this.buf.subarray(1, len + 1); this.buf = this.buf.subarray(len + 2);
      if (this.buf[0] !== 0x7e && this.buf.length) this.buf = Buffer.concat([Buffer.from([0x7e]), this.buf]);
      const w = this.waiter; this.waiter = null;
      if (crc16(frame.subarray(0, frame.length - 2)) !== frame.readUInt16LE(frame.length - 2)) return w.reject(new Error('damaged HDLC frame (check sum)'));
      w.resolve(frame);
    }
  }
  // HDLC: parse address fields to find the control byte and the information field
  hdlcParts(frame) {
    let i = 2; while (!(frame[i] & 1)) i++; i++; while (!(frame[i] & 1)) i++; i++;
    const control = frame[i];
    const segmented = (frame.readUInt16BE(0) & 0x0800) !== 0;
    const info = frame.length > i + 3 ? frame.subarray(i + 3, frame.length - 2) : Buffer.alloc(0);
    return { control, segmented, info };
  }
  // Sends one APDU and returns the answer; with high security, both are ciphered and checked
  async request(apdu) {
    if (!this.sec || !GLO[apdu[0]]) return this.send(apdu);
    // With key agreement, reads after the association go as general-ciphering with a freshly agreed key
    if (this.sec.keyAgreement && this.associated && apdu[0] === 0xc0) {
      const answer = await this.send(generalCipher(this.sec, apdu));
      if (answer[0] === 0xd8) throw new Error('the meter could not open our key-agreement request (check that it holds our agreement public key, and that we have its agreement key)');
      if (answer[0] !== 0xdd) return answer;
      try { return generalDecipher(this.sec, answer); } catch (e) {
        if (/security check/.test(e.message)) throw new Error('the meter\'s answer failed its security check (check our agreement private key matches the one the meter has)');
        throw e;
      }
    }
    // Once associated, a dedicated key (if any) protects everything; before that, the global key
    const ded = this.sec.dedicatedKey && this.associated && DED[apdu[0]];
    const ciphered = ded ? cipher(this.sec, DED[apdu[0]], apdu, this.sec.dedicatedKey) : cipher(this.sec, GLO[apdu[0]], apdu);
    // With general-signing, reads after the association are also signed, and the meter must sign its answer
    const signing = this.sec.generalSigning && this.associated && apdu[0] === 0xc0;
    let answer = await this.send(signing ? generalSign(this.sec, ciphered) : ciphered);
    if (signing) {
      if (answer[0] === 0xd8) throw new Error('the meter refused our signed request (check that it holds our certificate, and that it allows general-signing)');
      answer = generalVerify(this.sec, answer);
    }
    if ([0xd4, 0xd7].includes(answer[0])) {
      if (!this.sec.dedicatedKey) throw new Error('the meter answered with a dedicated key we did not agree');
      return decipher(this.sec, answer, this.sec.dedicatedKey);
    }
    if ([0xcc, 0xcf, 0x28].includes(answer[0])) return decipher(this.sec, answer);
    return answer; // plain exception or error answers
  }
  async send(apdu) {
    if (this.transport === 'wrapper') {
      const h = Buffer.alloc(8);
      h.writeUInt16BE(1, 0); h.writeUInt16BE(this.client, 2); h.writeUInt16BE(this.logical, 4); h.writeUInt16BE(apdu.length, 6);
      this.sock.write(Buffer.concat([h, apdu]));
      return this.next();
    }
    this.sock.write(this.frame((this.nr << 5) | 0x10 | (this.ns << 1), Buffer.concat([Buffer.from([0xe6, 0xe6, 0x00]), apdu])));
    this.ns = (this.ns + 1) & 7;
    let data = Buffer.alloc(0);
    for (;;) {
      const p = this.hdlcParts(await this.next());
      if ((p.control & 1) === 0) this.nr = ((p.control >> 1) + 1) & 7; // I-frame from the meter
      else if ((p.control & 0xef) === 0x1f || (p.control & 0xef) === 0x43) throw new Error('the meter closed the HDLC link');
      data = Buffer.concat([data, p.info]);
      if (!p.segmented) break;
      this.sock.write(this.frame((this.nr << 5) | 0x11)); // receive ready: send the next segment
    }
    return data[0] === 0xe6 ? data.subarray(3) : data;
  }
  async connect() {
    await this.open();
    if (this.transport === 'hdlc') {
      this.sock.write(this.frame(0x93));
      const ua = this.hdlcParts(await this.next());
      if ((ua.control & 0xef) !== 0x63) throw new Error('the meter did not accept the HDLC link (check the logical and physical address)');
    }
    if (!this.sec) {
      const problem = aareProblem(await this.send(aarqApdu(this.s.security, this.s.password)));
      if (problem) throw new Error(problem);
      return;
    }
    // HLS pass 1 and 2: ciphered association request, the meter answers with its title and challenge
    const aare = await this.send(aarqHighApdu(this.sec));
    const problem = aareProblem(aare, true);
    if (problem) throw new Error(problem);
    const parts = aareParts(aare);
    if (!parts.title || !parts.challenge || !parts.user) throw new Error('the meter did not answer with high security (it may not support HLS, or uses another client address)');
    this.sec.meterTitle = parts.title;
    const initiate = parts.user[0] === 0x28 ? decipher(this.sec, parts.user) : parts.user;
    if (initiate[0] === 0x0e) throw new Error('the meter rejected the session settings (confirmed service error)');
    if (initiate[0] !== 0x08) throw new Error('unexpected InitiateResponse from the meter');
    // Pass 3: prove we hold the keys by signing the meter's challenge (reply_to_HLS_authentication).
    // This still goes with the global key; the dedicated key takes over once both sides are proven.
    const proof = this.sec.ecdsa
      ? ecdsaSign(this.sec, parts.challenge)
      : hlsProof(this.sec.ek, this.sec.ak, this.sec.title, this.sec.nextCounter(), parts.challenge, this.sec.suite);
    const action = Buffer.concat([Buffer.from('c301c1000f0000280000ff010109', 'hex'), berLength(proof.length), proof]);
    const reply = await this.request(action);
    if (reply[0] !== 0xc7) throw new Error('unexpected answer to the security check');
    if (reply[3] !== 0) {
      const what = this.sec.ecdsa ? 'check our private key matches the certificate the meter has, and the system title' : 'check the authentication key and system title';
      throw new Error(reply[3] === 3 ? `the meter refused our security proof (${what})` : `the meter refused the security check (result ${reply[3]})`);
    }
    // Pass 4: the meter proves it holds the keys by signing our challenge
    const [theirs] = reply[4] === 1 && reply[5] === 0 ? axdr(reply, 6) : [null];
    if (!Buffer.isBuffer(theirs)) throw new Error('the meter did not return its security proof');
    if (this.sec.ecdsa) {
      if (!ecdsaVerify(this.sec, parts.challenge, theirs)) throw new Error('the meter\'s signature is wrong (it is not the meter whose public key we have); stopped');
    } else {
      if (theirs.length !== 17) throw new Error('the meter did not return its security proof');
      const expected = hlsProof(this.sec.ek, this.sec.ak, this.sec.meterTitle, theirs.readUInt32BE(1), this.sec.challenge, this.sec.suite);
      if (!crypto.timingSafeEqual(expected, theirs)) throw new Error('the meter\'s security proof is wrong (it does not hold the same keys); stopped');
    }
    this.associated = true; // from here on, the dedicated key (if any) protects every message
  }
}

// Invocation counters for high security, kept in a file next to the config so they only ever go up,
// even after a restart (meters refuse a counter they have already seen).
const counters = {
  file: configPath.replace(/\.json$/i, '') + '.state.json',
  data: null,
  next(key, start) {
    if (!this.data) { try { this.data = JSON.parse(fs.readFileSync(this.file, 'utf8')); } catch { this.data = {}; } }
    const n = Math.max(Number(this.data[key] || 0), Number(start || 0)) + 1;
    this.data[key] = n;
    fs.writeFileSync(this.file, JSON.stringify(this.data, null, 2));
    return n;
  }
};

async function readDlms(s) {
  const out = [];
  const session = new DlmsSession(s);
  try {
    await session.connect();
    for (const p of s.points) {
      try {
        const cls = Number(p.class ?? 3);
        let value = await session.request(getApdu(cls, p.obis, Number(p.attribute ?? 2))).then(getResult);
        if (typeof value !== 'number') throw new Error(`the value is not a number (${Buffer.isBuffer(value) ? 'text' : typeof value}); pick a numeric object`);
        if ((cls === 3 || cls === 4) && p.apply_scaler !== false) {
          const su = await session.request(getApdu(cls, p.obis, 3)).then(getResult);
          if (Array.isArray(su) && typeof su[0] === 'number') value *= Math.pow(10, su[0]);
        }
        value *= p.scale ?? 1;
        out.push({ metric: String(p.metric).toLowerCase(), value: Math.round(value * 1e6) / 1e6, unit: p.unit || undefined, ts: new Date().toISOString() });
      } catch (e) { log(`! ${s.name || s.host} ${p.metric} (${p.obis}): ${e.message}`); }
    }
  } catch (e) {
    const why = { ECONNREFUSED: `nothing is answering on ${s.host}:${session.sock?.remotePort || s.port || ''} (check the IP address, port and that the meter's TCP port is switched on)`,
      EHOSTUNREACH: `${s.host} can't be reached from this computer`, ETIMEDOUT: `${s.host} didn't answer in time` }[e.code];
    log(`! ${s.name || s.host}: ${why || e.message}`);
  } finally { session.close(); }
  return out;
}

// ---------------------------------------------------------------- streaming text (weighbridge indicators)
const UNIT = { kg: 1, t: 1000, lb: 0.45359237, lbs: 0.45359237, g: 0.001 };
function parseLine(line) {
  const raw = line.replace(/[\x00-\x08\x0b-\x1f\x7f]/g, ' ').trim();
  const all = [...raw.matchAll(/([+-]?)\s*(\d+(?:[.,]\d+)?)\s*(kg|lbs|lb|t|g)?\b/gi)];
  if (!all.length) return null;
  const m = all[all.length - 1];
  const kg = Number(m[2].replace(',', '.')) * (m[1] === '-' ? -1 : 1) * (UNIT[(m[3] || 'kg').toLowerCase()] || 1);
  const up = raw.toUpperCase();
  const steady = /\bST\b|\bS$|\bSTABLE\b/.test(up) ? true : /\bUS\b|\bM$|\bMOTION\b/.test(up) ? false : null;
  return Number.isFinite(kg) ? { kg: Math.round(kg * 100) / 100, steady } : null;
}

function watchText(s, push) {
  // Sends a weight once it has been steady, then waits for the scale to empty (below min_kg) before the next.
  const minKg = s.min_kg ?? 200;
  let history = []; let sentThisLoad = false; let buffer = '';
  const connect = () => {
    const sock = net.createConnection({ host: s.host, port: s.port });
    sock.setEncoding('latin1');
    sock.on('connect', () => log(`connected to ${s.name || s.host}:${s.port}`));
    sock.on('data', (chunk) => {
      buffer += chunk;
      const lines = buffer.split(/\r\n|\r|\n|\x03/); buffer = (lines.pop() || '').slice(-200);
      for (const line of lines) {
        const r = parseLine(line); if (!r) continue;
        history = [...history.slice(-9), r.kg];
        const calm = history.length >= 5 && Math.max(...history.slice(-5)) - Math.min(...history.slice(-5)) <= (s.steady_within_kg ?? 10);
        const steady = r.steady ?? calm;
        if (r.kg < minKg) { sentThisLoad = false; continue; }
        if (steady && !sentThisLoad) {
          sentThisLoad = true;
          push(s, [{ metric: String(s.metric || 'net_kg').toLowerCase(), value: r.kg, unit: 'kg', ts: new Date().toISOString() }]);
          log(`${s.name || s.host}: ${r.kg} kg steady, queued`);
        }
      }
    });
    sock.on('error', (e) => log(`! ${s.name || s.host}: ${e.message}`));
    sock.on('close', () => { log(`${s.name || s.host}: connection closed, retrying in 10s`); setTimeout(connect, 10000); });
  };
  connect();
}

// ---------------------------------------------------------------- sending, with a queue for outages
const queues = new Map(); // device_key -> readings[]
function push(s, readings) {
  if (!readings.length) return;
  const q = queues.get(s.device_key) || [];
  q.push(...readings);
  if (q.length > MAX_QUEUE) q.splice(0, q.length - MAX_QUEUE);
  queues.set(s.device_key, q);
}

let sending = false;
async function flush() {
  if (sending) return; sending = true;
  try {
    for (const [key, q] of queues) {
      const cutoff = Date.now() - MAX_AGE_MS;
      while (q.length && Date.parse(q[0].ts) < cutoff) q.shift();
      while (q.length) {
        const batch = q.slice(0, MAX_PER_REQUEST);
        let res;
        try {
          res = await fetch(INGEST, { method: 'POST', headers: { apikey: PUBLIC_KEY, 'Content-Type': 'application/json', 'Content-Profile': 'iot' }, body: JSON.stringify({ p_key: key, p_readings: batch }) });
        } catch (e) { log(`! can't reach Get-ly (${e.message}); ${q.length} readings kept to send later`); return; }
        if (res.ok) { q.splice(0, batch.length); continue; }
        const body = await res.json().catch(() => ({}));
        if (res.status === 429 || body.code === 'PT429') { log('! Get-ly asked to slow down; trying again next round'); break; }
        if (body.code === 'PT401') { log(`! device key ${key.slice(0, 9)}… was refused. Check it in Get-ly → Devices. Dropping ${q.length} readings.`); q.length = 0; break; }
        log(`! Get-ly refused a batch: ${body.message || res.status}. Dropping those ${batch.length} readings.`);
        q.splice(0, batch.length);
      }
    }
  } finally { sending = false; }
}

// ---------------------------------------------------------------- run
(async () => {
  if (testOnly) {
    for (const s of sources.filter((x) => x.type === 'modbus' || x.type === 'dlms')) {
      const r = s.type === 'dlms' ? await readDlms(s) : await readModbus(s);
      for (const x of r) console.log(`${s.name || s.host}  ${x.metric} = ${x.value}${x.unit ? ' ' + x.unit : ''}`);
    }
    if (sources.some((x) => x.type === 'text')) console.log('Text sources are not tested with --test; run normally and watch the log.');
    process.exit(0);
  }
  log(`Get-ly connector started with ${sources.length} source(s) from ${configPath}`);
  for (const s of sources) {
    if (s.type === 'text') watchText(s, push);
    else {
      const every = Math.max(10, Number(s.every_seconds || config.every_seconds || 60)) * 1000;
      const tick = async () => { push(s, s.type === 'dlms' ? await readDlms(s) : await readModbus(s)); };
      tick(); setInterval(tick, every);
    }
  }
  setInterval(flush, 15000);
  setTimeout(flush, 3000);
})();

function EXAMPLE() {
  return {
    every_seconds: 60,
    sources: [
      {
        name: 'Main incomer meter', type: 'modbus', host: '192.168.1.50', port: 502, unit_id: 1,
        device_key: 'iotk_paste_the_device_key_from_getly_here',
        points: [
          { metric: 'energy', address: 0, function: 3, type: 'float32', word_order: 'big', scale: 1, unit: 'kWh' },
          { metric: 'power_kw', address: 52, function: 4, type: 'float32', scale: 0.001, unit: 'kW' }
        ]
      },
      {
        name: 'Smart meter (DLMS)', type: 'dlms', transport: 'wrapper', host: '192.168.1.70', port: 4059,
        security: 'low', password: '00000000', client_address: 17, logical_address: 1, physical_address: 17,
        device_key: 'iotk_paste_the_device_key_from_getly_here',
        points: [
          { metric: 'energy', obis: '1.0.1.8.0.255', class: 3, attribute: 2, scale: 0.001, unit: 'kWh' },
          { metric: 'voltage_l1', obis: '1.0.32.7.0.255', class: 3, unit: 'V' }
        ]
      },
      { name: 'Weighbridge 1', type: 'text', host: '192.168.1.60', port: 4001, metric: 'net_kg', min_kg: 200,
        device_key: 'iotk_paste_the_weighbridge_device_key_here' }
    ]
  };
}
