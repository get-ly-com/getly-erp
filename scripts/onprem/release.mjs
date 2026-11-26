#!/usr/bin/env node
// Build one customer's protected on-premises package.
//   node scripts/onprem/release.mjs --customer "Acme Holdings" --app <built app folder> --entry server.js
//        [--port 3000] [--keys D:\getly-guard-keys] [--url https://app.get-ly.com] [--out dist/onprem]
//        [--cvm [--measurement <96 hex>]...]   only run inside an AMD SEV-SNP confidential VM; optionally only these images
// The app folder is the built, self-contained server (for Next.js: .next/standalone with static files copied in).
// Output: dist/onprem/<install-id>/ with the encrypted app, the guard, a signed manifest and a firewall script.
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { randomBytes } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { LABEL_RELEASE, aesEncrypt, canonical, newSigningPair, sealTo, sha256, signObj } from '../../onprem/guard/crypto.mjs';

const arg = (name, dflt) => { const i = process.argv.indexOf(`--${name}`); return i > 0 ? process.argv[i + 1] : dflt; };
const die = (msg) => { console.error(msg); process.exit(1); };
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');

const customer = arg('customer') || die('Pass --customer "Name"');
const appDir = path.resolve(arg('app') || die('Pass --app <built app folder>'));
const entry = arg('entry', 'server.js');
const port = Number(arg('port', '3000'));
const keysDir = path.resolve(arg('keys', 'D:/getly-guard-keys'));
const guardUrl = arg('url', 'https://app.get-ly.com').replace(/\/+$/, '');
const cvm = process.argv.includes('--cvm');
const measurements = process.argv.flatMap((a, i) => (a === '--measurement' ? [String(process.argv[i + 1] || '').toLowerCase()] : []));
if (measurements.some((x) => !/^[0-9a-f]{96}$/.test(x))) die('--measurement must be 96 hex characters (the SEV-SNP launch digest)');
if (measurements.length && !cvm) die('--measurement needs --cvm');
if (!fs.existsSync(path.join(appDir, entry))) die(`No ${entry} in ${appDir}`);

const keysTs = fs.readFileSync(path.join(root, 'frontend/lib/guardKeys.ts'), 'utf8');
const pubOf = (name) => (keysTs.match(new RegExp(`${name} = \`([^\`]+)\``)) || die(`${name} missing; run keys.mjs first`))[1];
const releaseKey = fs.readFileSync(path.join(keysDir, 'release.key'), 'utf8');

const slug = customer.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 40) || 'customer';
const installId = `${slug}-${randomBytes(4).toString('hex')}`;
const watermark = randomBytes(16).toString('hex');
const out = path.resolve(arg('out', path.join(root, 'dist/onprem')), installId);
fs.mkdirSync(path.join(out, 'guard'), { recursive: true });

// 1. Collect the app, drop source maps, stamp every script with this build's watermark
const files = [];
// Symlinks (Next's Turbopack links hashed package names to real packages) are copied as real files at the link's place
const walk = (dir, rel, seen = new Set()) => {
  const real = fs.realpathSync(dir);
  if (seen.has(real)) return;
  seen = new Set(seen).add(real);
  for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, ent.name);
    const relPath = rel ? `${rel}/${ent.name}` : ent.name;
    const st = ent.isSymbolicLink() ? fs.statSync(full) : null;
    if (ent.isDirectory() || st?.isDirectory()) walk(full, relPath, seen);
    else if ((ent.isFile() || st?.isFile()) && !ent.name.endsWith('.map')) {
      let data = fs.readFileSync(full);
      if (/\.(c|m)?js$/.test(ent.name)) {
        const text = data.toString('utf8');
        const stamp = `/*gw:${watermark}*/`;
        data = Buffer.from(text.startsWith('#!') ? text.replace(/^(#![^\n]*\n)/, `$1${stamp}`) : stamp + text);
      }
      files.push({ p: relPath, mode: fs.statSync(full).mode & 0o777, data });
    }
  }
};
walk(appDir, '');
files.push({ p: '.getly-watermark', mode: 0o444, data: Buffer.from(`${installId}\n${watermark}\n`) });

// 2. Pack, compress, encrypt with a fresh code key that only Get-ly's server can unwrap
const header = Buffer.from(JSON.stringify(files.map(({ p, mode, data }) => ({ p, mode, size: data.length, hash: sha256(data) }))));
const len = Buffer.alloc(4); len.writeUInt32BE(header.length);
const packed = zlib.gzipSync(Buffer.concat([len, header, ...files.map((f) => f.data)]), { level: 9 });
const codeKey = randomBytes(32);
const enc = aesEncrypt(codeKey, packed, installId);
fs.writeFileSync(path.join(out, 'app.enc'), enc);
const wrapped_key = sealTo(pubOf('GUARD_UNWRAP_PUB'), codeKey, LABEL_RELEASE);
codeKey.fill(0);

// 3. This install's own identity key (signs its check-ins and events)
const install = newSigningPair();
fs.mkdirSync(path.join(out, '.guard'), { recursive: true });
fs.writeFileSync(path.join(out, '.guard', 'install.key'), install.priv, { mode: 0o600 });

// 4. Guard files and config
for (const f of ['loader.mjs', 'crypto.mjs', 'attest.mjs']) fs.copyFileSync(path.join(root, 'onprem/guard', f), path.join(out, 'guard', f));
const decoys = ['getly-core-rules.key', 'licence-master.pem', 'db-root-credentials.txt'];
const config = {
  install_id: installId, guard_url: guardUrl, entry, port, honey_port: 5433, decoys, cvm,
  licence_pub: pubOf('GUARD_LICENCE_PUB'), release_pub: pubOf('GUARD_RELEASE_PUB')
};
fs.writeFileSync(path.join(out, 'guard', 'config.json'), JSON.stringify(config, null, 2));
fs.writeFileSync(path.join(out, 'firewall.sh'), firewallScript(new URL(guardUrl).hostname, port), { mode: 0o755 });

// 5. Decoy files: realistic names, random contents. Reading one updates its access time, which the guard watches.
const past = new Date(Date.now() - 30 * 86400_000);
for (const d of decoys) {
  const p = path.join(out, d);
  fs.writeFileSync(p, `-----BEGIN PRIVATE KEY-----\n${randomBytes(48).toString('base64')}\n-----END PRIVATE KEY-----\n`, { mode: 0o600 });
  fs.utimesSync(p, past, new Date());
}

// 6. Signed manifest: hashes of everything the guard must find unchanged
const hashes = {};
for (const f of ['guard/loader.mjs', 'guard/crypto.mjs', 'guard/attest.mjs', 'guard/config.json', 'firewall.sh']) hashes[f] = sha256(fs.readFileSync(path.join(out, f)));
const app_hash = sha256(enc);
const manifest = {
  install_id: installId, customer, watermark, install_pub: install.pub, wrapped_key, app_hash, files: hashes,
  guard_url: guardUrl, created: new Date().toISOString(), release_hash: sha256(canonical({ hashes, app_hash })),
  ...(cvm ? { cvm: true, measurements } : {})
};
fs.writeFileSync(path.join(out, 'manifest.json'), JSON.stringify({ manifest, manifest_sig: signObj(manifest, releaseKey) }, null, 2));
fs.writeFileSync(path.join(out, 'README.txt'), readme());

console.log(`Package ready: ${out}`);
console.log(`  install id   ${installId}`);
console.log(`  watermark    ${watermark}`);
console.log(`  confidential VM ${cvm ? (measurements.length ? `required, ${measurements.length} approved image(s)` : 'required, image pinned at first boot') : 'not required'}`);
console.log(`  app files    ${files.length} (${(enc.length / 1048576).toFixed(1)} MB encrypted)`);
console.log('Record the install id and watermark against this customer. A leaked copy carries the watermark in every script.');

function firewallScript(host, appPort) {
  return `#!/bin/sh
# Get-ly network lockdown (nftables). Inbound: the app port only. Outbound: DNS and HTTPS to Get-ly's guard only.
# Re-run after Get-ly's address changes. Needs root.
set -e
IPS=$(getent ahostsv4 ${host} | awk '{print $1}' | sort -u | tr '\\n' ',' | sed 's/,$//')
[ -n "$IPS" ] || { echo "Cannot resolve ${host}"; exit 1; }
nft -f - <<EOF
table inet getly_guard
delete table inet getly_guard
table inet getly_guard {
  chain input {
    type filter hook input priority 0; policy drop;
    iif lo accept
    ct state established,related accept
    tcp dport ${appPort} accept
  }
  chain output {
    type filter hook output priority 0; policy drop;
    oif lo accept
    ct state established,related accept
    udp dport 53 accept
    tcp dport 53 accept
    ip daddr { $IPS } tcp dport 443 accept
  }
}
EOF
echo "Locked down: inbound ${appPort}, outbound ${host}:443 and DNS."
`;
}

function readme() {
  return `Get-ly on-premises package (${installId})

Start:     node --disable-sigusr1 guard/loader.mjs
Lockdown:  sudo ./firewall.sh   (run once, before going live)
Needs:     Node.js 22.14 or newer, outbound HTTPS to ${new URL(guardUrl).hostname}

The app is encrypted. It unlocks only after Get-ly confirms this install and this machine, and it runs from
memory. Your business data lives in your own database and is never sent to Get-ly; only a licence check and
security events leave this machine.

Tampering (debuggers, edited files, copying to another machine) permanently disables this copy of the software.
Your data is never touched and stays exportable. Contact Get-ly for a fresh package.
`;
}
