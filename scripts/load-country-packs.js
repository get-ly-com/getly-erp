#!/usr/bin/env node
// Loads valid country packs into Supabase via RPC accounting.load_country_pack(p_pack jsonb) (migration 116).
// Usage: SUPABASE_URL=... SUPABASE_SERVICE_ROLE_KEY=... node scripts/load-country-packs.js [--only=AE,SA] [--dry-run]
// Runs the validator first; only packs that pass are loaded.
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { PACK_DIR } = require('./country-pack-common');

const args = process.argv.slice(2);
const onlyArg = args.find(a => a.startsWith('--only='));
const ONLY = onlyArg ? onlyArg.split('=')[1].toUpperCase().split(',') : null;
const DRY = args.includes('--dry-run');
const URL_ = (process.env.SUPABASE_URL || '').replace(/\/$/, '');
const KEY = process.env.SUPABASE_SERVICE_ROLE_KEY;

function passingPacks() {
  let out;
  try { out = execFileSync(process.execPath, [path.join(__dirname, 'validate-country-packs.js'), ...(onlyArg ? [onlyArg] : [])], { encoding: 'utf8' }); }
  catch (e) { out = e.stdout || ''; }
  return out.split('\n').filter(l => l.startsWith('PASS ')).map(l => l.slice(5, 7));
}

async function main() {
  if (!DRY && (!URL_ || !KEY)) { console.error('SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY required'); process.exit(1); }
  const isos = passingPacks().filter(i => !ONLY || ONLY.includes(i));
  console.log(`${isos.length} valid packs to load${DRY ? ' (dry run)' : ''}`);
  let failed = 0;
  for (const iso of isos) {
    const pack = JSON.parse(fs.readFileSync(path.join(PACK_DIR, `${iso}.json`), 'utf8'));
    if (DRY) { console.log(`would load ${iso}`); continue; }
    const res = await fetch(`${URL_}/rest/v1/rpc/load_country_pack`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', apikey: KEY, authorization: `Bearer ${KEY}`, 'Content-Profile': 'accounting', 'Accept-Profile': 'accounting' },
      body: JSON.stringify({ p_pack: pack }),
    });
    const text = await res.text();
    if (res.ok) console.log(`ok   ${iso} ${text.slice(0, 200)}`);
    else { failed++; console.error(`FAIL ${iso}: HTTP ${res.status} ${text.slice(0, 300)}`); }
  }
  if (failed) process.exit(1);
}
main().catch(e => { console.error(e.message); process.exit(1); });
