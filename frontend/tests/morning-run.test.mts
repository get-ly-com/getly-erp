// The scheduled sending loop, against a pretend database: nothing leaves this machine
import test from 'node:test';
import assert from 'node:assert/strict';

process.env.NEXT_PUBLIC_SUPABASE_URL = 'http://db.test';
process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY = 'anon';
process.env.CRON_SECRET = 'cron-test';
process.env.APP_ORIGIN = 'https://app.example.test';
for (const name of ['EINVOICE_SERVER_KEY', 'SERVER_KEY_AUTOMATIONS']) process.env[name] = 'x'.repeat(32); // not a real key

const person = (user: string) => ({ run: `run-${user}`, tenant: 't', user, whatsapp: false, phone: null });
const mine = {
  scope: 'personal',
  company: 'Acme',
  name: 'Sam',
  date: '2026-12-22',
  currency: 'GBP',
  tenant: 't',
  user: 'u',
  cash: [],
  owed: [],
  owed_total: 0,
  overdue_total: 0,
  proposals: [],
  shifts: [],
  approvals: [],
  failed: [],
  tasks: [],
};
const task = { title: 'Fix the till', due_date: '2026-12-22', priority: 'high', overdue: false };

async function runWith(queue: (string | null)[], dataFor: (user: string) => any) {
  const calls: { fn: string; body: any }[] = [];
  const realFetch = globalThis.fetch;
  globalThis.fetch = (async (input: any, init: any) => {
    const url = String(input?.url || input);
    assert.ok(url.startsWith('http://db.test/'), `unexpected call to ${url}`);
    const fn = url.split('/rpc/')[1];
    const body = JSON.parse(String(init?.body || '{}'));
    calls.push({ fn, body });
    const reply = (v: any, status = 200) =>
      new Response(JSON.stringify(v), { status, headers: { 'Content-Type': 'application/json' } });
    if (fn === 'morning_srv_due') {
      const next = queue.shift();
      return reply(next ? [person(next)] : []);
    }
    if (fn === 'morning_srv_data') {
      const d = dataFor(body.p_user);
      return d ? reply(d) : reply({ message: 'boom' }, 400);
    }
    if (fn === 'morning_srv_send') return reply({ status: 'sending' });
    return reply(null);
  }) as any;
  const out: any = {};
  const res: any = {
    setHeader() {},
    status(c: number) {
      out.code = c;
      return res;
    },
    json(b: any) {
      out.body = b;
      return res;
    },
  };
  try {
    const mod: any = await import('../pages/api/morning/run');
    const handler = typeof mod.default === 'function' ? mod.default : mod.default.default;
    await handler({ method: 'POST', headers: { authorization: 'Bearer cron-test' }, body: {}, query: {} } as any, res);
  } finally {
    globalThis.fetch = realFetch;
  }
  return {
    ...out,
    calls,
    runs: (fn: string) =>
      calls
        .filter((c) => c.fn === fn)
        .map((c) => c.body.p_run)
        .sort(),
  };
}

test('everyone claimed is sent, skipped or recorded as failed, once each', async () => {
  const r = await runWith(['a', 'quiet', null, 'blocked', 'broken', 'b'], (u) =>
    u === 'broken'
      ? null
      : u === 'quiet'
        ? mine
        : u === 'blocked'
          ? { scope: 'personal', blocked: 'Two-step needed' }
          : { ...mine, tasks: [task] },
  );
  assert.equal(r.code, 200, JSON.stringify(r.body));
  assert.deepEqual(r.runs('morning_srv_send'), ['run-a', 'run-b']);
  assert.deepEqual(r.runs('morning_srv_skip'), ['run-blocked', 'run-quiet']);
  assert.deepEqual(r.runs('morning_srv_fail'), ['run-broken']);
  assert.equal(
    r.calls.find((c: any) => c.fn === 'morning_srv_skip' && c.body.p_run === 'run-blocked').body.p_reason,
    'Two-step needed',
  );
  assert.equal(r.body.due, 5);
});

test('staff emails never ask for yesterday’s company figures', async () => {
  const r = await runWith(['a'], () => ({ ...mine, tasks: [task] }));
  assert.equal(
    r.calls.some((c: any) => c.fn === 'morning_srv_yesterday'),
    false,
  );
});

test('it stops when nobody is due', async () => {
  const r = await runWith([], () => null);
  assert.equal(r.body.due, 0);
  assert.ok(r.calls.length <= 12);
});
