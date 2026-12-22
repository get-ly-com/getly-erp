import assert from 'node:assert/strict';
import { test } from 'node:test';
import { type PushoverItem, requestBody, sendAll, sendOne } from '../lib/pushoverSend.ts';

const item = (id: number, account = 'a'): PushoverItem => ({
  id, account, version: 3, token: 't'.repeat(30), user: 'u'.repeat(30), device: null, sound: null, title: 'New lead', message: 'Jane', url: null, priority: 0, at: 1
});
const reply = (status: number, body: unknown, headers: Record<string, string> = {}) =>
  (async () => new Response(JSON.stringify(body), { status, headers })) as unknown as typeof fetch;

test('leaves out empty device, sound and link', () => {
  assert.deepEqual(Object.keys(requestBody(item(1))).sort(), ['message', 'priority', 'timestamp', 'title', 'token', 'user']);
  assert.equal(requestBody({ ...item(1), url: 'https://app.erpjoy.com/x' }).url_title, 'Open in ErpJoy');
});

test('reports a delivered message with the messages left this month', async () => {
  const r = await sendOne(item(1), reply(200, { status: 1 }, { 'X-Limit-App-Remaining': '9999', 'X-Limit-App-Limit': '10000' }));
  assert.deepEqual(r, { id: 1, result: 'ok', quota_left: 9999, quota_limit: 10000 });
});

test('tells refused keys apart from a refused message, a used-up quota and an outage', async () => {
  assert.equal((await sendOne(item(1), reply(400, { status: 0, user: 'invalid', errors: ['user identifier is invalid'] }))).result, 'bad_keys');
  assert.equal((await sendOne(item(1), reply(400, { status: 0, token: 'invalid', errors: ['x'] }))).result, 'bad_keys');
  assert.equal((await sendOne(item(1), reply(400, { status: 0, message: 'cannot be blank', errors: ['message'] }))).result, 'refused');
  assert.deepEqual(await sendOne(item(1), reply(429, { status: 0 }, { 'X-Limit-App-Reset': '1800000000' })), { id: 1, result: 'quota', reset: 1800000000 });
  assert.equal((await sendOne(item(1), reply(500, null))).result, 'retry');
  assert.equal((await sendOne(item(1), (async () => { throw new Error('offline'); }) as any)).result, 'retry');
});

test('never repeats a token in an error', async () => {
  const r = await sendOne(item(1), (async () => { throw new Error(`failed with ${'t'.repeat(30)}`); }) as any);
  assert.ok(!JSON.stringify(r).includes('t'.repeat(30)));
});

test('stops trying a company whose keys were refused, and still sends the others', async () => {
  let bad = 0;
  const post = (async (_: string, init: any) => {
    const isBad = JSON.parse(init.body).user.startsWith('x');
    if (isBad) bad += 1;
    return new Response(JSON.stringify(isBad ? { status: 0, user: 'invalid' } : { status: 1 }), { status: isBad ? 400 : 200 });
  }) as any;
  const badOnes = Array.from({ length: 20 }, (_, i) => ({ ...item(i, 'bad'), user: 'x'.repeat(30) }));
  const results = await sendAll([...badOnes, item(100, 'good')], post);
  assert.ok(bad <= 2, `tried ${bad} times`);
  assert.equal(results.filter((r) => r.result === 'bad_keys').length, 20);
  assert.equal(results.find((r) => r.id === 100)?.result, 'ok');
  assert.ok(results.every((r) => r.version === 3));
});

test('uses at most two connections and answers for every message', async () => {
  let open = 0; let most = 0;
  const post = (async () => {
    open += 1; most = Math.max(most, open);
    await new Promise((done) => setTimeout(done, 5));
    open -= 1;
    return new Response('{"status":1}', { status: 200 });
  }) as any;
  const results = await sendAll(Array.from({ length: 12 }, (_, i) => item(i, String(i))), post);
  assert.equal(most, 2);
  assert.equal(new Set(results.map((r) => r.id)).size, 12);
});

test('hands back what it has no time for', async () => {
  let clock = 0;
  const post = (async () => { clock += 20000; return new Response('{"status":1}', { status: 200 }); }) as any;
  const results = await sendAll(Array.from({ length: 6 }, (_, i) => item(i)), post, () => clock);
  assert.equal(results.length, 6);
  assert.ok(results.some((r) => r.result === 'later'));
});
