import test from 'node:test';
import assert from 'node:assert/strict';
import { APP_HOSTS } from '@/lib/appHosts';
import { dnsLines, domainProblem } from '@/lib/appDomain';
import { NEW_KEY, keyProblems, keyState } from '@/lib/companyApi';
import { verdict } from '@/lib/domainVerdict';

const base = { proof: 'erpjoy-1', texts: ['erpjoy-1'], cname: ['cname.vercel-dns.com'], a: [], points: true, connected: true as boolean | null, note: '', target: 'cname.vercel-dns.com' };

test('goes live only when proven, pointing here and HTTPS is on', () => {
  assert.deepEqual([verdict(base).proved, verdict(base).points], [true, true]);
  assert.equal(verdict({ ...base, texts: [] }).proved, false);
  assert.equal(verdict({ ...base, connected: null }).points, false);
  assert.equal(verdict({ ...base, connected: false, note: 'In use elsewhere' }).detail, 'In use elsewhere');
});

test('says which record is wrong', () => {
  assert.match(verdict({ ...base, points: false, cname: ['old.host.com'] }).detail, /points to old\.host\.com now/);
  assert.match(verdict({ ...base, points: false, cname: [], texts: ['other'] }).detail, /CNAME record was not found.*different value/);
});

test('takes full addresses only, and not ours', () => {
  assert.equal(domainProblem('https://App.Brand.co.uk/login'), null);
  for (const bad of ['brand', 'brand.com', 'app brand.com', 'app.erpjoy.com', 'x.vercel.app']) assert.ok(domainProblem(bad), bad);
});

test('lists nothing to add before an address is saved', () => {
  assert.deepEqual(dnsLines({ domain: null }, 't'), []);
  assert.deepEqual(dnsLines({ domain: 'app.b.com', proof_name: '_erpjoy.app.b.com', proof: 'p' }, 't').map((r) => [r.type, r.name, r.value]), [['CNAME', 'app.b.com', 't'], ['TXT', '_erpjoy.app.b.com', 'p']]);
});

test('knows our own addresses from a company’s', () => {
  for (const ours of ['app.erpjoy.com', 'localhost:3000', 'multi-saas-abc.vercel.app']) assert.ok(APP_HOSTS.test(ours), ours);
  for (const theirs of ['app.brand.com', 'app.erpjoy.com.evil.com', 'erpjoy.co']) assert.ok(!APP_HOSTS.test(theirs), theirs);
});

test('checks a new key and shows a stopped one', () => {
  assert.equal(keyProblems({ ...NEW_KEY, name: 'Gulf reseller' }), null);
  assert.deepEqual(Object.keys(keyProblems({ ...NEW_KEY, scopes: [], max: '0' })!), ['name', 'scopes', 'max']);
  const key = { revoked_at: null, working: true } as any;
  assert.deepEqual([keyState(key).label, keyState({ ...key, revoked_at: 'x' }).label, keyState({ ...key, working: false }).pill], ['Working', 'Stopped', 'rejected']);
});
