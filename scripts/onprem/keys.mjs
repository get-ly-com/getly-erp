#!/usr/bin/env node
// One-time: make Get-ly's three guard key pairs. Private keys go to a folder OUTSIDE the repo; public keys are
// written to frontend/lib/guardKeys.ts (safe to commit).
//   release  (Ed25519)  signs every customer build        private: build machine only
//   unwrap   (X25519)   unlocks the code key at check-in  private: server env GUARD_UNWRAP_KEY
//   licence  (Ed25519)  signs short-lived licences        private: server env GUARD_LICENCE_KEY
// Usage: node scripts/onprem/keys.mjs --out D:\getly-guard-keys [--force]
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { newSigningPair, newWrapPair } from '../../onprem/guard/crypto.mjs';

const arg = (name, dflt) => { const i = process.argv.indexOf(`--${name}`); return i > 0 ? process.argv[i + 1] : dflt; };
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const out = path.resolve(arg('out', 'D:/getly-guard-keys'));
if (out.startsWith(root)) { console.error('Keep the private keys outside the repo.'); process.exit(1); }
if (fs.existsSync(path.join(out, 'release.key')) && !process.argv.includes('--force')) {
  console.error(`Keys already exist in ${out}. Replacing them breaks every shipped build. Pass --force only if you mean it.`);
  process.exit(1);
}
fs.mkdirSync(out, { recursive: true });

const release = newSigningPair();
const unwrap = newWrapPair();
const licence = newSigningPair();
const put = (name, pem) => fs.writeFileSync(path.join(out, name), pem, { mode: 0o600 });
put('release.key', release.priv);
put('unwrap.key', unwrap.priv);
put('licence.key', licence.priv);

const lit = (pem) => '`' + pem.trim() + '\n`';
fs.writeFileSync(path.join(root, 'frontend/lib/guardKeys.ts'),
  `// Public halves of Get-ly's guard keys (made by scripts/onprem/keys.mjs). Private halves never enter the repo.\n` +
  `export const GUARD_RELEASE_PUB = ${lit(release.pub)};\nexport const GUARD_UNWRAP_PUB = ${lit(unwrap.pub)};\nexport const GUARD_LICENCE_PUB = ${lit(licence.pub)};\n`);

console.log(`Private keys written to ${out} (back this folder up somewhere offline).`);
console.log('Public keys written to frontend/lib/guardKeys.ts.');
console.log('Set on the app server: GUARD_UNWRAP_KEY = unwrap.key, GUARD_LICENCE_KEY = licence.key.');
