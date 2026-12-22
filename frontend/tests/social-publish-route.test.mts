// The publishing route against a pretend database and Discord. Nothing real is called.
import { test, beforeEach, after } from 'node:test';
import assert from 'node:assert/strict';

process.env.NEXT_PUBLIC_SUPABASE_URL = 'https://db.example';
process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY = 'anon';
process.env.CRON_SECRET = 'cron-secret-for-tests';
for (const name of ['EINVOICE_SERVER_KEY', 'SERVER_KEY_AUTOMATIONS', 'SERVER_KEY_WAKE']) process.env[name] = 'server-key-for-tests-0123456789-abcdef';
const { default: handler } = await import('@/pages/api/social/publish');

const HOOK = `https://discord.com/api/webhooks/123456789012345678/${'a'.repeat(68)}`;
const realFetch = globalThis.fetch;
let calls: { fn: string; body: any }[] = [];
let posts: any[] = [];
let followUps: any[] = [];
let discord: () => Response;
let recordFails = 0;

const item = (id: string, extra = {}) => ({ [id.startsWith('s') ? 'send' : 'target']: id, account: 'acc', network: 'discord', platform: 'discord', external_id: '1', tokens: { access_token: HOOK }, body: 'Hello', root_id: '1', parent_id: '1', ...extra });
const json = (value: unknown, status = 200) => new Response(JSON.stringify(value), { status, headers: { 'Content-Type': 'application/json' } });

beforeEach(() => {
  calls = []; posts = []; followUps = []; recordFails = 0;
  discord = () => json({ id: '555' });
  globalThis.fetch = (async (url: any, init: any) => {
    const fn = String(url).match(/rpc\/(\w+)/)?.[1];
    if (!fn) { calls.push({ fn: 'discord', body: null }); return discord(); }
    const body = JSON.parse(init.body);
    calls.push({ fn, body });
    if (fn === 'social_srv_due') return json(posts.splice(0, body.p_limit));
    if (fn === 'social_srv_followups_due') return json(followUps.splice(0, body.p_limit));
    if (fn === 'social_srv_published' && recordFails-- > 0) return json({ message: 'down' }, 500);
    return json(null);
  }) as any;
});
after(() => { globalThis.fetch = realFetch; });

async function run(headers: Record<string, string> = { authorization: 'Bearer cron-secret-for-tests' }) {
  const out: any = { status: 0 };
  const res: any = { setHeader() {}, status(code: number) { out.status = code; return res; }, json(value: any) { out.body = value; return res; } };
  await handler({ method: 'POST', headers } as any, res);
  return out;
}
const named = (fn: string) => calls.filter((c) => c.fn === fn);

test('strangers can’t start it', async () => {
  assert.equal((await run({})).status, 403);
  assert.equal(calls.length, 0);
});

test('each post is claimed only when it is about to be sent', async () => {
  posts = [item('t1'), item('t2')];
  followUps = [item('s1')];
  const out = await run();
  assert.deepEqual(out.body.done.map((d: any) => d.status), ['published', 'published', 'sent']);
  assert.ok(named('social_srv_due').every((c) => c.body.p_limit === 1));
  assert.deepEqual(calls.map((c) => c.fn).slice(0, 4), ['social_srv_due', 'discord', 'social_srv_published', 'social_srv_due']);
});

test('a lost answer is recorded as failed for good', async () => {
  posts = [item('t1')];
  discord = () => new Response('gateway timeout', { status: 504 });
  await run();
  const [failed] = named('social_srv_failed');
  assert.equal(failed.body.p_retry, false);
  assert.match(failed.body.p_error, /may or may not/);
});

test('a post that went out but couldn’t be written down is never set to go again', async () => {
  posts = [item('t1')];
  recordFails = 2;
  await run();
  assert.equal(named('discord').length, 1);
  assert.equal(named('social_srv_failed')[0].body.p_retry, false);
});

test('a refused follow-up asks for the account to be connected again', async () => {
  followUps = [item('s1')];
  discord = () => json({ message: 'Unknown Webhook' }, 404);
  await run();
  assert.equal(named('social_srv_followup_done')[0].body.p_reconnect, true);
});
