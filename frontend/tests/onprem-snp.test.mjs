import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { X509Certificate, createPrivateKey, randomBytes, sign } from 'node:crypto';
import { REPORT_LEN, parseReport, verifyReport, vcekUrl } from '../lib/guardSnp.mjs';

// Fake, test-only AMD chain (tests/fixtures/snp). Real AMD-signed reports are tested on a confidential VM.
const fx = (f) => fs.readFileSync(new URL(`./fixtures/snp/${f}`, import.meta.url));
const chains = { Genoa: { ark: fx('ark.pem').toString(), ask: fx('ask.pem').toString() } };
const vcekDer = fx('vcek.der');
const vcekKey = createPrivateKey(fx('vcek.key'));

function fakeReport({ policy = 0x30000n, reportData = randomBytes(64), vmpl = 0, signingKey = 0, family = 0x19, model = 0x11 } = {}) {
  const b = Buffer.alloc(REPORT_LEN);
  b.writeUInt32LE(3, 0x00);
  b.writeBigUInt64LE(policy, 0x08);
  b.writeUInt32LE(vmpl, 0x30);
  b.writeUInt32LE(1, 0x34);
  b.writeUInt32LE(signingKey << 2, 0x48);
  reportData.copy(b, 0x50);
  randomBytes(48).copy(b, 0x90);
  Buffer.from([3, 0, 0, 0, 0, 0, 20, 209]).copy(b, 0x180);
  b[0x188] = family; b[0x189] = model; b[0x18a] = 1;
  randomBytes(64).copy(b, 0x1a0);
  const sig = sign('sha384', b.subarray(0, 0x2a0), { key: vcekKey, dsaEncoding: 'ieee-p1363' });
  Buffer.from(sig.subarray(0, 48)).reverse().copy(b, 0x2a0);
  Buffer.from(sig.subarray(48)).reverse().copy(b, 0x2e8);
  return { b, reportData: reportData.toString('hex') };
}
const opts = (expectReportData, extra = {}) => ({ chains, getVcek: async () => vcekDer, expectReportData, ...extra });

test('a genuine report for this check-in passes', async () => {
  const { b, reportData } = fakeReport();
  const r = await verifyReport(b, opts(reportData));
  assert.equal(r.ok, true, r.reason);
  assert.equal(r.product, 'Genoa');
  assert.equal(r.measurement.length, 96);
});

test('debug-mode VM, migration agent, wrong privilege level and VLEK are refused', async () => {
  for (const [args, why] of [[{ policy: 0x30000n | (1n << 19n) }, /debug/], [{ policy: 0x30000n | (1n << 18n) }, /migration/], [{ vmpl: 1 }, /privilege/], [{ signingKey: 1 }, /VLEK/]]) {
    const { b, reportData } = fakeReport(args);
    const r = await verifyReport(b, opts(reportData));
    assert.equal(r.ok, false); assert.match(r.reason, why);
  }
});

test('a replayed report (made for another check-in) is refused', async () => {
  const { b } = fakeReport();
  const r = await verifyReport(b, opts(randomBytes(64).toString('hex')));
  assert.equal(r.ok, false); assert.match(r.reason, /this check-in/);
});

test('editing any signed byte breaks the signature', async () => {
  const { b, reportData } = fakeReport();
  b[0x95] ^= 1;
  const r = await verifyReport(b, opts(reportData));
  assert.equal(r.ok, false); assert.match(r.reason, /signature/);
});

test('a chip certificate not issued under the pinned root is refused', async () => {
  const { b, reportData } = fakeReport();
  const { AMD_CHAINS } = await import('../lib/amdRoots.ts').catch(() => ({ AMD_CHAINS: null }));
  const realGenoa = AMD_CHAINS?.Genoa || { ark: fx('ark.pem').toString(), ask: fx('ark.pem').toString() };
  const r = await verifyReport(b, { ...opts(reportData), chains: { Genoa: realGenoa } });
  assert.equal(r.ok, false); assert.match(r.reason, /not signed/);
});

test('pinned real AMD roots are intact', () => {
  const src = fs.readFileSync(new URL('../lib/amdRoots.ts', import.meta.url), 'utf8');
  const pems = src.match(/-----BEGIN CERTIFICATE-----[\s\S]+?-----END CERTIFICATE-----/g);
  assert.equal(pems.length, 6);
  for (let i = 0; i < 6; i += 2) {
    const ask = new X509Certificate(pems[i]), ark = new X509Certificate(pems[i + 1]);
    assert.ok(ark.verify(ark.publicKey) && ask.verify(ark.publicKey));
  }
});

test('chip certificate address uses product, chip id and reported TCB', () => {
  const { b } = fakeReport();
  const url = vcekUrl('Genoa', parseReport(b));
  assert.match(url, /^https:\/\/kdsintf\.amd\.com\/vcek\/v1\/Genoa\/[0-9a-f]{128}\?blSPL=3&teeSPL=0&snpSPL=20&ucodeSPL=209$/);
});
