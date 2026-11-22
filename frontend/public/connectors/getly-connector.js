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
 *   text    A networked weighbridge indicator (or anything) that streams lines of text over TCP,
 *           such as "ST,GS,+0012340 kg". Sends the weight in kg when it is steady.
 *
 * It only reads. It never writes to a meter or PLC. Readings that can't be sent (no internet) are kept
 * in memory and sent when the connection comes back, up to 7 days (Get-ly refuses older readings).
 * Keep the config file private: it holds device keys.
 */
'use strict';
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
  } else if (s.type === 'text') {
    if (!s.port) fail(`${where}: port is missing.`);
  } else fail(`${where}: type must be "modbus" or "text".`);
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
    for (const s of sources.filter((x) => x.type === 'modbus')) {
      const r = await readModbus(s);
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
      const tick = async () => { push(s, await readModbus(s)); };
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
      { name: 'Weighbridge 1', type: 'text', host: '192.168.1.60', port: 4001, metric: 'net_kg', min_kg: 200,
        device_key: 'iotk_paste_the_weighbridge_device_key_here' }
    ]
  };
}
