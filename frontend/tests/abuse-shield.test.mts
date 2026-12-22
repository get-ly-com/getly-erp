import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { limitProblem, sendingMessage, settingProblems } from '@/lib/abuseShield';
import { isHuman } from '@/lib/turnstile';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const good = { free_new: '30', free_daily: '100', paid_new: '300', paid_daily: '2000', new_days: '14', pause_score: '60' };

test('good rules pass, and mistakes show next to their field', () => {
  assert.equal(settingProblems(good), null);
  assert.equal(settingProblems({ ...good, new_days: '0' }), null);
  assert.deepEqual(Object.keys(settingProblems({ ...good, free_daily: '', pause_score: '5' }) || {}), ['free_daily', 'pause_score']);
  assert.deepEqual(Object.keys(settingProblems({ ...good, paid_new: '3000' }) || {}), ['paid_new']);
  assert.ok(settingProblems({ ...good, free_new: '1.5' })?.free_new);
});

test('an own limit may be empty or zero, but not nonsense', () => {
  for (const ok of ['', ' ', '0', '250']) assert.equal(limitProblem(ok), null);
  for (const bad of ['-1', '2.5', 'lots', '100001']) assert.ok(limitProblem(bad));
});

test('a company sees a notice only when its email waits', () => {
  assert.equal(sendingMessage(null), null);
  assert.equal(sendingMessage({ state: 'ok', limit: 30 }), null);
  assert.match(sendingMessage({ state: 'full', limit: 2000 })!.text, /2,000 emails a day/);
  assert.match(sendingMessage({ state: 'paused', name: true })!.text, /company names/);
  // Contract and signing emails have no queue, so nobody may be told that they wait
  for (const m of [sendingMessage({ state: 'full', limit: 30 }), sendingMessage({ state: 'paused' }), sendingMessage({ state: 'paused', name: true })]) assert.match(m!.text, /signing requests and messages are not sent/);
  assert.match(sendingMessage({ state: 'full', limit: 0 })!.text, /Practice companies/);
  assert.doesNotMatch(sendingMessage({ state: 'paused' })!.text, /score|risk/i);
});

const answers = (ok: boolean, body: unknown) => (async () => ({ ok, json: async () => body })) as unknown as typeof fetch;
test('the robot check passes only on a clear yes', async () => {
  assert.equal(await isHuman('s', 'a', '1.1.1.1', answers(true, { success: true })), true);
  assert.equal(await isHuman('s', 'a', '', answers(true, { success: false })), false);
  assert.equal(await isHuman('s', 'a', '', answers(true, { success: 'yes' })), false);
  assert.equal(await isHuman('s', 'a', '', answers(false, { success: true })), false);
  assert.equal(await isHuman('s', 'a', '', (async () => { throw new Error('down'); }) as unknown as typeof fetch), false);
  for (const bad of ['', null, 5, 'x'.repeat(3000)]) assert.equal(await isHuman('s', bad, '', answers(true, { success: true })), false);
  assert.equal(await isHuman('', 'a', '', answers(true, { success: true })), false);
});

test('every screen that creates a company uses the shared function with the robot check', () => {
  const files = (dir: string): string[] => readdirSync(dir).flatMap((f) => { const p = path.join(dir, f); return statSync(p).isDirectory() ? files(p) : /\.tsx?$/.test(f) ? [p] : []; });
  const direct = ['pages', 'components', 'lib'].flatMap((d) => files(path.join(ROOT, d))).filter((f) => /post\(['"`]\/api\/tenants['"`]/.test(readFileSync(f, 'utf8')));
  assert.deepEqual(direct.map((f) => path.basename(f)), ['createCompany.ts']);
});
