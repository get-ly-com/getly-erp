// How the visitor blocking list is loaded when the database is slow or down (lib/shieldServer.ts)
import { test, beforeEach, afterEach, mock } from 'node:test';
import assert from 'node:assert/strict';
import { decide } from '@/lib/shield';
import { shieldCheck } from '@/lib/shieldProxy';
import { rulesFor } from '@/lib/shieldServer';

const RULE = { enabled: true, country_mode: 'block', rules: [{ kind: 'ip', value: '203.0.113.7' }] };
const realFetch = globalThis.fetch;
type Answer = { after: number; body?: unknown; status?: number };
let answers: Record<string, Answer>;
let calls: string[];
let background: Promise<unknown>[];
const defer = (work: Promise<unknown>) => { background.push(work); };

// Lets waiting promises run, without moving the clock
const settle = async () => { for (let i = 0; i < 20; i++) await new Promise((done) => setImmediate(done)); };
const pass = async (ms: number) => { await settle(); mock.timers.tick(ms); await settle(); };
const load = async (ref: string) => {
  const seen: { done: boolean; rules?: unknown } = { done: false };
  rulesFor('shop', ref, defer).then((rules) => { seen.done = true; seen.rules = rules; });
  await settle();
  return seen;
};

const blocks = (rules: any, ip: string) => decide(rules, { ip, country: '', browser: '', os: '', referrer: '' })?.kind ?? null;

beforeEach(() => {
  process.env.NEXT_PUBLIC_SUPABASE_URL = 'https://db.test';
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY = 'public';
  process.env.SERVER_KEY_GUARD = 'test-only-key-for-the-guard-0000000000';
  calls = [];
  background = [];
  mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.parse('2026-12-23T12:00:00Z') });
  mock.method(console, 'error', () => {});
  mock.method(AbortSignal, 'timeout', (ms: number) => {
    const stop = new AbortController();
    setTimeout(() => stop.abort(new Error('timeout')), ms);
    return stop.signal;
  });
  globalThis.fetch = ((url: string, init: RequestInit) => {
    const name = String(url).split('/').pop() || '';
    calls.push(name);
    const { after, body = null, status = 200 } = answers[name];
    return new Promise((done, fail) => {
      setTimeout(() => done(new Response(JSON.stringify(body), { status })), after);
      init.signal?.addEventListener('abort', () => fail(init.signal?.reason));
    });
  }) as typeof fetch;
});
afterEach(() => { mock.timers.reset(); mock.restoreAll(); globalThis.fetch = realFetch; });

test('a slow list lets the visitor in after a moment, and is used as soon as it arrives', async () => {
  answers = { guard_shield_load: { after: 4000, body: RULE } };
  const first = await load('slow-shop');
  await pass(1400);
  assert.equal(first.done, false);
  await pass(200);
  assert.deepEqual([first.done, first.rules], [true, null]);
  assert.ok(background.length, 'the load goes on after the answer is sent');
  const second = await load('slow-shop');
  assert.equal(second.done, true, 'later visitors do not wait again for the same load');
  await pass(2500);
  const third = await load('slow-shop');
  assert.ok(third.rules, 'the list that came late is used');
  assert.equal(calls.length, 1);
});

test('a failed load is not taken for "no rules" for a whole minute', async () => {
  answers = { guard_shield_load: { after: 10, status: 503 } };
  const first = await load('failing-shop');
  await pass(20);
  assert.deepEqual([first.done, first.rules], [true, null]);
  const soon = await load('failing-shop');
  assert.equal(soon.done, true);
  assert.equal(calls.length, 1, 'the database gets a pause between tries');
  answers = { guard_shield_load: { after: 10, body: RULE } };
  await pass(5000);
  const again = await load('failing-shop');
  await pass(20);
  assert.ok(again.rules);
  assert.equal(calls.length, 2);
});

test('rules that loaded before keep working while the database is down', async () => {
  answers = { guard_shield_load: { after: 10, body: RULE } };
  await load('steady-shop');
  await pass(20);
  answers = { guard_shield_load: { after: 10, status: 503 } };
  for (const wait of [61_000, 600_000, 3_600_000]) {
    await pass(wait);
    const seen = await load('steady-shop');
    await pass(20);
    assert.ok(seen.rules, `after ${wait} ms`);
  }
});

test('an address without rules is asked for once a minute only', async () => {
  answers = { guard_shield_load: { after: 10, body: null } };
  await load('plain-shop');
  await pass(20);
  await load('plain-shop');
  await pass(30_000);
  await load('plain-shop');
  assert.equal(calls.length, 1);
});

test('a slow provider list does not hold back the other rules, and joins them when it arrives', async () => {
  const networks = { AS64500: { holder: 'Example', refreshed_at: '2026-12-23T00:00:00Z' } };
  answers = {
    guard_shield_load: { after: 10, body: { ...RULE, networks, rules: [...RULE.rules, { kind: 'isp', value: 'AS64500' }] } },
    guard_shield_ranges: { after: 5000, body: ['198.51.100.0/24'] }
  };
  const first = await load('provider-shop');
  await pass(20);
  await pass(1500);
  assert.equal(blocks(first.rules, '203.0.113.7'), 'ip');
  assert.equal(blocks(first.rules, '198.51.100.9'), null);
  await pass(4000);
  const later = await load('provider-shop');
  assert.equal(blocks(later.rules, '198.51.100.9'), 'isp');
});

test('a provider list that never loads does not slow visitors down or switch off the other rules', async () => {
  const networks = { AS64501: { holder: 'Example', refreshed_at: '2026-12-23T00:00:00Z' } };
  answers = {
    guard_shield_load: { after: 10, body: { ...RULE, networks, rules: [...RULE.rules, { kind: 'isp', value: 'AS64501' }] } },
    guard_shield_ranges: { after: 10, status: 503 }
  };
  await load('stuck-shop');
  await pass(20);
  await pass(20);
  for (let i = 0; i < 3; i++) {
    await pass(6000);
    const tries = calls.length;
    const seen = await load('stuck-shop');
    assert.equal(seen.done, true, 'no waiting');
    assert.equal(blocks(seen.rules, '203.0.113.7'), 'ip');
    assert.ok(calls.length > tries, 'and the list is asked for again');
    await pass(20);
    await pass(20);
  }
});

test('a load that never answers is given up and tried again', async () => {
  answers = { guard_shield_load: { after: 999_999, body: RULE } };
  await load('hanging-shop');
  await pass(10_000);
  answers = { guard_shield_load: { after: 10, body: RULE } };
  await pass(5000);
  const again = await load('hanging-shop');
  await pass(20);
  assert.ok(again.rules);
  assert.equal(calls.length, 2);
});

test('visitors who arrive together share one load, and removed rules stop working', async () => {
  answers = { guard_shield_load: { after: 10, body: RULE } };
  const together = [await load('busy-shop'), await load('busy-shop'), await load('busy-shop')];
  await pass(20);
  assert.ok(together.every((v) => v.rules));
  assert.equal(calls.length, 1);
  answers = { guard_shield_load: { after: 10, body: null } };
  await pass(61_000);
  await load('busy-shop');
  await pass(20);
  assert.equal((await load('busy-shop')).rules, null);
});

test('made-up addresses cannot pile up requests, and the platform rules still load', async () => {
  answers = { guard_shield_load: { after: 9000, body: null } };
  const all = await Promise.all(Array.from({ length: 200 }, (_, i) => load(`made-up-${i}`)));
  assert.equal(calls.length, 50);
  assert.equal(all.filter((v) => v.done).length, 150, 'the rest are let in at once');
  void rulesFor('platform', null, defer);
  await settle();
  assert.equal(calls.length, 51);
  await pass(9000);
  await load('made-up-199');
  assert.equal(calls.length, 52, 'there is room again afterwards');
  await pass(9000);
});

test('an old load that was pushed out does not replace newer rules', async () => {
  answers = { guard_shield_load: { after: 9000, status: 503 } };
  await load('pushed-shop');
  answers = { guard_shield_load: { after: 0, body: null } };
  for (let round = 0; round < 45; round++) {
    await Promise.all(Array.from({ length: 49 }, (_, i) => load(`other-${round}-${i}`)));
    await pass(1);
  }
  answers = { guard_shield_load: { after: 10, body: RULE } };
  const newer = await load('pushed-shop');
  await pass(20);
  assert.ok(newer.rules);
  await pass(9000);
  assert.ok((await load('pushed-shop')).rules);
});

test('a shop page waits for both lists at once, not one after the other', async () => {
  await pass(600_000);
  answers = { guard_shield_load: { after: 8000, body: RULE } };
  const headers = new Headers({ host: 'app.erpjoy.com', 'x-real-ip': '198.51.100.1' });
  let done = false;
  void shieldCheck({ nextUrl: { pathname: '/shop/two-lists' }, headers } as any, defer).then(() => { done = true; });
  await settle();
  assert.equal(calls.length, 2);
  await pass(1600);
  assert.equal(done, true);
  await pass(8000);
});
