// Get-ly on-premises guard. Start with:  node --disable-sigusr1 guard/loader.mjs
// It unlocks the encrypted app only after Get-ly confirms this install and machine, runs it from memory, keeps
// checking in, and watches for tampering. On tampering it destroys its own code copy. It never touches business data.
import fs from 'node:fs';
import os from 'node:os';
import net from 'node:net';
import path from 'node:path';
import zlib from 'node:zlib';
import inspector from 'node:inspector';
import { spawn, execFileSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { LABEL_BOOT, aesDecrypt, checkinBinding, newWrapPair, openSealed, sha256, signObj, verifyObj } from './crypto.mjs';
import { cvmAvailable, snpReport } from './attest.mjs';

const HOME = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const at = (...p) => path.join(HOME, ...p);
const SHRED_MARK = at('.guard', 'shredded');
const RUN_NOTE = at('.guard', 'run');
const log = (msg) => console.log(`[guard ${new Date().toISOString()}] ${msg}`);

if (fs.existsSync(SHRED_MARK)) {
  console.error('This copy of Get-ly was disabled after tampering. Your data is safe. Contact Get-ly for a fresh package.');
  process.exit(3);
}

const { manifest, manifest_sig } = JSON.parse(fs.readFileSync(at('manifest.json'), 'utf8'));
const config = JSON.parse(fs.readFileSync(at('guard', 'config.json'), 'utf8'));
const installKey = fs.readFileSync(at('.guard', 'install.key'), 'utf8');

let child = null;
let runDir = null;
let unpackedHashes = null;
let licence = null;
let stopping = false;
const outbox = [];

// ---------- events (layer numbers match the Get-ly guard plan) ----------
async function post(route, body) {
  const res = await fetch(`${config.guard_url}/api/guard/${route}`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body), signal: AbortSignal.timeout(15000)
  });
  const json = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(json.error || `HTTP ${res.status}`);
  return json;
}

async function report(layer, kind, severity, detail = {}) {
  const ev = { install_id: manifest.install_id, layer, kind, severity, detail, ts: Date.now(), nonce: randomBytes(16).toString('hex') };
  outbox.push({ ...ev, sig: signObj(ev, installKey) });
  await flush();
}
async function flush() {
  while (outbox.length) {
    const ev = outbox[0];
    if (Date.now() - ev.ts > 4 * 60 * 1000) {
      // Too old for the server's clock window: re-sign with a fresh time, keep the original time in the detail
      const fresh = { ...ev, detail: { ...ev.detail, happened_at: new Date(ev.ts).toISOString() }, ts: Date.now() };
      delete fresh.sig;
      outbox[0] = { ...fresh, sig: signObj(fresh, installKey) };
    }
    try { await post('event', outbox[0]); outbox.shift(); } catch { return; }
  }
}

// ---------- layer 15: crypto-shred (code only, never data) ----------
async function shred(reason, layer, detail = {}) {
  if (stopping) return;
  stopping = true;
  log(`TAMPER: ${reason}. Destroying this code copy.`);
  try { child?.kill('SIGKILL'); } catch {}
  wipeRunDir();
  for (const f of [at('app.enc'), at('.guard', 'install.key')]) {
    try { const n = fs.statSync(f).size; fs.writeFileSync(f, randomBytes(Math.min(n, 1 << 20))); fs.rmSync(f, { force: true }); } catch {}
  }
  fs.writeFileSync(SHRED_MARK, `${new Date().toISOString()} ${reason}\n`);
  await Promise.race([report(layer, 'shred', 'critical', { reason, ...detail }).catch(() => {}), new Promise((r) => setTimeout(r, 8000))]);
  setTimeout(() => process.exit(4), 250);
}

function wipeRunDir() {
  if (!runDir) return;
  try { fs.rmSync(runDir, { recursive: true, force: true }); } catch {}
  try { fs.rmSync(RUN_NOTE, { force: true }); } catch {}
  runDir = null;
}

// A hard kill (power cut, kill -9) skips cleanup; remove that run's decrypted copy on the next start
function clearStaleRun() {
  try {
    const prev = fs.readFileSync(RUN_NOTE, 'utf8').trim();
    if (/[\\/]getly-[A-Za-z0-9]{6}$/.test(prev)) fs.rmSync(prev, { recursive: true, force: true });
    fs.rmSync(RUN_NOTE, { force: true });
  } catch {}
}

// ---------- layer 5: debugger and injection traps ----------
function debugHooks() {
  const bad = [];
  if (inspector.url()) bad.push('inspector open');
  if (!process.execArgv.includes('--disable-sigusr1')) bad.push('started without --disable-sigusr1');
  const flags = [...process.execArgv, ...(process.env.NODE_OPTIONS || '').split(/\s+/)].filter(Boolean);
  if (flags.some((f) => /^--(inspect|debug|require|import|loader|experimental-loader|cpu-prof|heap-prof)|^-r$/.test(f))) bad.push(`flags ${flags.join(' ')}`);
  return bad;
}

// ---------- layer 4: integrity ----------
function integrityFaults() {
  const faults = [];
  if (!verifyObj(manifest, manifest_sig, config.release_pub)) faults.push('manifest signature');
  for (const [f, h] of Object.entries(manifest.files)) {
    try { if (sha256(fs.readFileSync(at(f))) !== h) faults.push(f); } catch { faults.push(`${f} missing`); }
  }
  try { if (sha256(fs.readFileSync(at('app.enc'))) !== manifest.app_hash) faults.push('app.enc'); } catch { faults.push('app.enc missing'); }
  if (runDir && unpackedHashes) {
    for (const [p, h] of unpackedHashes) {
      try { if (sha256(fs.readFileSync(path.join(runDir, p))) !== h) faults.push(`running code ${p}`); } catch { faults.push(`running code ${p} missing`); }
    }
  }
  return faults;
}

// ---------- layer 9: this machine ----------
function fingerprint() {
  let machineId = '';
  try { machineId = fs.readFileSync('/etc/machine-id', 'utf8').trim(); } catch {}
  if (!machineId && process.platform === 'win32') {
    try { machineId = (execFileSync('reg', ['query', 'HKLM\\SOFTWARE\\Microsoft\\Cryptography', '/v', 'MachineGuid'], { encoding: 'utf8' }).match(/MachineGuid\s+REG_SZ\s+(\S+)/) || [])[1] || ''; } catch {}
  }
  const macs = Object.values(os.networkInterfaces()).flat().filter((n) => n && !n.internal && n.mac && n.mac !== '00:00:00:00:00:00').map((n) => n.mac).sort();
  const cpu = os.cpus();
  return sha256(JSON.stringify({ machineId, cpu: cpu[0]?.model, cores: cpu.length, macs: [...new Set(macs)] }));
}

// ---------- layer 6/8/18: check in, get a licence and (at boot) the one-boot code key ----------
async function checkin(state) {
  const eph = newWrapPair();
  const body = { fp: fingerprint(), eph_pub: eph.pub, ts: Date.now(), nonce: randomBytes(16).toString('hex'), state };
  const signed = { install_id: manifest.install_id, ...body, release_hash: manifest.release_hash };
  let attest;
  if (config.cvm && state.phase === 'boot') {
    // Layer 2: proof from the CPU that this is a genuine, non-debug confidential VM, made for this check-in only
    const { report, aux, provider } = snpReport(checkinBinding({ install_id: manifest.install_id, nonce: body.nonce, eph_pub: body.eph_pub, fp: body.fp }));
    attest = { provider, report: report.toString('base64'), aux: aux ? aux.toString('base64') : null };
  }
  const res = await post('checkin', { manifest, manifest_sig, ...body, attest, sig: signObj(signed, installKey) });
  const l = res.licence;
  if (!l || l.install_id !== manifest.install_id || l.nonce !== body.nonce || !verifyObj(l, res.licence_sig, config.licence_pub)) {
    throw new Error('Licence from Get-ly did not verify');
  }
  if (l.action === 'shred') return shred(`licence refused: ${l.status}`, l.status === 'machine' ? 9 : /^(attestation|measurement|chip)/.test(l.status) ? 2 : 18);
  if (l.action === 'stop') { console.error(`Get-ly refused to start: ${l.status}. Your data is untouched.`); stopping = true; try { child?.kill('SIGTERM'); } catch {} wipeRunDir(); setTimeout(() => process.exit(7), 250); return null; }
  if (l.action !== 'run') throw new Error(`Licence not issued (${l.status})`);
  licence = l;
  const key = res.key_box ? openSealed(eph.privateKey, res.key_box, LABEL_BOOT) : null;
  return key;
}

// ---------- layers 16/17: decrypt into memory and start the app ----------
function unpack(key) {
  const packed = aesDecrypt(key, fs.readFileSync(at('app.enc')), manifest.install_id);
  key.fill(0);
  const raw = zlib.gunzipSync(packed);
  const hlen = raw.readUInt32BE(0);
  const header = JSON.parse(raw.subarray(4, 4 + hlen).toString('utf8'));
  const ram = process.platform === 'linux' && fs.existsSync('/dev/shm') ? '/dev/shm' : os.tmpdir();
  if (ram !== '/dev/shm') log('WARNING: no RAM disk on this system; decrypted code goes to the temp folder. Use Linux in production.');
  runDir = fs.mkdtempSync(path.join(ram, 'getly-'));
  fs.chmodSync(runDir, 0o700);
  fs.writeFileSync(RUN_NOTE, runDir);
  unpackedHashes = new Map();
  let off = 4 + hlen;
  for (const f of header) {
    const data = raw.subarray(off, off + f.size);
    off += f.size;
    if (sha256(data) !== f.hash) throw new Error(`Corrupt package at ${f.p}`);
    const dest = path.join(runDir, f.p);
    if (!dest.startsWith(runDir + path.sep)) throw new Error('Bad path in package');
    fs.mkdirSync(path.dirname(dest), { recursive: true, mode: 0o700 });
    fs.writeFileSync(dest, data, { mode: f.mode });
    if (/\.(c|m)?js$/.test(f.p) || f.p === config.entry) unpackedHashes.set(f.p, f.hash);
  }
  raw.fill(0);
}

function startApp() {
  const env = { ...process.env, PORT: String(config.port), HOSTNAME: process.env.HOSTNAME_BIND || '0.0.0.0' };
  for (const k of Object.keys(env)) if (/^NODE_(OPTIONS|INSPECT|DEBUG)/.test(k)) delete env[k];
  child = spawn(process.execPath, ['--disable-sigusr1', config.entry], { cwd: runDir, env, stdio: 'inherit' });
  child.on('exit', (code) => {
    if (stopping) return;
    log(`App stopped (code ${code}).`);
    report(6, 'app_exit', 'warn', { code }).finally(() => { wipeRunDir(); process.exit(code || 1); });
  });
}

// ---------- layer 11: trip wires ----------
const decoyTimes = new Map();
function armDecoys() {
  for (const d of config.decoys || []) { try { decoyTimes.set(d, fs.statSync(at(d)).atimeMs); } catch {} }
}
function checkDecoys() {
  for (const [d, t] of decoyTimes) {
    try {
      const s = fs.statSync(at(d));
      if (s.atimeMs !== t) { decoyTimes.set(d, s.atimeMs); report(11, 'decoy_opened', 'high', { file: d, at: new Date(s.atimeMs).toISOString() }); }
    } catch { decoyTimes.delete(d); report(11, 'decoy_removed', 'high', { file: d }); }
  }
}
function honeyPort() {
  if (!config.honey_port) return;
  const srv = net.createServer((sock) => {
    report(11, 'honey_port_probe', 'high', { from: sock.remoteAddress, port: config.honey_port });
    sock.destroy();
  });
  srv.on('error', () => log(`Trip-wire port ${config.honey_port} is busy; skipping it.`));
  srv.listen(config.honey_port, '0.0.0.0');
  srv.unref();
}

// ---------- main ----------
async function main() {
  clearStaleRun();
  const dbg = debugHooks();
  if (dbg.length) {
    if (!process.execArgv.includes('--disable-sigusr1') && dbg.length === 1) {
      console.error('Start with:  node --disable-sigusr1 guard/loader.mjs');
      process.exit(2);
    }
    return shred(`debugger: ${dbg.join(', ')}`, 5);
  }
  const faults = integrityFaults();
  if (faults.length) return shred(`files changed: ${faults.join(', ')}`, 4);
  if (config.cvm && !cvmAvailable()) {
    console.error('This package only runs inside an AMD SEV-SNP confidential VM (Linux 6.7+). Nothing was changed.');
    process.exit(8);
  }

  let key;
  try { key = await checkin({ phase: 'boot', node: process.version, platform: process.platform }); }
  catch (err) { console.error(`Get-ly could not confirm this install: ${err.message}. Check outbound HTTPS to ${new URL(config.guard_url).hostname}.`); process.exit(5); }
  if (!key) return;

  unpack(key);
  startApp();
  armDecoys();
  honeyPort();
  log(`Get-ly running on port ${config.port}. Install ${manifest.install_id}.`);

  setInterval(() => { const d = debugHooks(); if (d.length) shred(`debugger: ${d.join(', ')}`, 5); }, 15_000).unref();
  setInterval(() => { const f = integrityFaults(); if (f.length) shred(`files changed: ${f.join(', ')}`, 4); }, 10 * 60_000).unref();
  setInterval(checkDecoys, 60_000).unref();
  setInterval(flush, 5 * 60_000).unref();

  const beat = async () => {
    try {
      const k = await checkin({ phase: 'heartbeat', uptime: Math.round(process.uptime()) });
      k?.fill(0);
    } catch (err) {
      log(`Check-in failed: ${err.message}`);
      if (licence && Date.now() > licence.exp) {
        // Offline too long is not tampering: lock (stop and wipe memory copy), keep the package for a later restart
        log('Licence expired without a check-in. Locking until Get-ly can be reached.');
        stopping = true; try { child?.kill('SIGTERM'); } catch {}
        wipeRunDir();
        process.exit(6);
      }
    }
    setTimeout(beat, (licence?.checkin_minutes || 60) * 60_000);
  };
  setTimeout(beat, (licence?.checkin_minutes || 60) * 60_000);
}

for (const sig of ['SIGINT', 'SIGTERM']) {
  process.on(sig, () => { stopping = true; try { child?.kill('SIGTERM'); } catch {} setTimeout(() => { wipeRunDir(); process.exit(0); }, 3000); });
}
process.on('exit', () => wipeRunDir());

main().catch((err) => { console.error(`Guard failed: ${err.message}`); wipeRunDir(); process.exit(1); });
