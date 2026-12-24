// Bills that arrive by email or WhatsApp use the limited server key: one upload place per file, never the full-access key.
import { test, afterEach } from 'node:test';
import assert from 'node:assert/strict';
import { parse } from '../pages/api/inbound/bills.ts';
import { AI_LATER, fileInbound, findInbox, inboxServer } from '../lib/billRead.ts';

const KEY = 'k'.repeat(40);
const TENANT = '11111111-1111-4111-8111-111111111111';
const PDF = Buffer.from('%PDF-1.4 test');
const saved = { ...process.env };
afterEach(() => { process.env = { ...saved }; });

type Answer = { data?: unknown; error?: { message: string; code?: string } | null };
function fake(answers: Record<string, Answer>, uploadError: unknown = null) {
  const calls: { name: string; args: any }[] = [];
  const db: any = {
    schema: () => ({ rpc: async (name: string, args: any) => { calls.push({ name, args }); return { data: null, error: null, ...answers[name] }; } }),
    storage: { from: (bucket: string) => ({ upload: async (path: string) => { calls.push({ name: 'upload', args: { bucket, path } }); return { error: uploadError }; } }) }
  };
  return { server: { db, key: KEY }, calls };
}

test('the server is off without its own limited key, even when the full-access key is there', () => {
  process.env.NEXT_PUBLIC_SUPABASE_URL = 'http://localhost:1';
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY = 'anon';
  process.env.SUPABASE_SERVICE_ROLE_KEY = 'x'.repeat(40);
  delete process.env.SERVER_KEY_AUTOMATIONS;
  assert.equal(inboxServer(), null);
  process.env.SERVER_KEY_AUTOMATIONS = KEY;
  assert.equal(inboxServer()?.key, KEY);
});

test('files one bill at the place the database gave and leaves it for a person to read', async () => {
  delete process.env.SUPABASE_SERVICE_ROLE_KEY;
  const { server, calls } = fake({ bill_inbox_srv_slot: { data: `${TENANT}/slot-a.pdf` }, bill_inbox_srv_add: { data: 'cap-1' } });
  assert.deepEqual(await fileInbound(server, TENANT, { name: 'a.pdf', bytes: PDF }, 'email', 'a@example.com', 'm1'), { id: 'cap-1' });
  assert.deepEqual(calls.map((c) => c.name), ['bill_inbox_srv_slot', 'upload', 'bill_inbox_srv_add', 'bill_inbox_srv_save']);
  assert.equal(calls[1].args.path, `${TENANT}/slot-a.pdf`);
  assert.equal(calls[3].args.p_error, AI_LATER);
  assert.ok(calls.filter((c) => c.name !== 'upload').every((c) => c.args.p_key === KEY));
});

test('skips a file that is not a PDF or picture without asking for a place', async () => {
  const { server, calls } = fake({});
  assert.deepEqual(await fileInbound(server, TENANT, { name: 'a.exe', bytes: Buffer.from('MZ') }, 'email', '', 'm1'), { skipped: 'type' });
  assert.equal(calls.length, 0);
});

test('stops when there is no upload place or the upload fails', async () => {
  const none = fake({ bill_inbox_srv_slot: { error: { message: 'full' } } });
  await assert.rejects(fileInbound(none.server, TENANT, { name: 'a.pdf', bytes: PDF }, 'email', '', 'm1'), /no upload place/);
  const failed = fake({ bill_inbox_srv_slot: { data: 'x' } }, new Error('no'));
  await assert.rejects(fileInbound(failed.server, TENANT, { name: 'a.pdf', bytes: PDF }, 'email', '', 'm1'), /upload failed/);
  assert.ok(!failed.calls.some((c) => c.name === 'bill_inbox_srv_add'));
});

test('an unknown address is nobody; a database fault is an error, not nobody', async () => {
  assert.equal(await findInbox(fake({}).server, { token: 'abc' }), null);
  await assert.rejects(findInbox(fake({ bill_inbox_srv_find: { error: { message: 'down' } } }).server, { token: 'abc' }), /lookup failed/);
});

test('a message sent again is skipped, and a final no from the database is not asked again', async () => {
  const again = fake({});
  assert.deepEqual(await fileInbound(again.server, TENANT, { name: 'a.pdf', bytes: PDF }, 'email', '', 'm1'), { skipped: 'already filed' });
  assert.deepEqual(again.calls.map((c) => c.name), ['bill_inbox_srv_slot']);
  const full = fake({ bill_inbox_srv_slot: { error: { message: 'full', code: 'P0001' } } });
  assert.deepEqual(await fileInbound(full.server, TENANT, { name: 'a.pdf', bytes: PDF }, 'email', '', 'm1'), { skipped: 'refused' });
});

test('the reference is the same for the same message and file, and different otherwise', async () => {
  const refOf = async (bytes: Buffer, id: string) => {
    const f = fake({}); await fileInbound(f.server, TENANT, { name: 'a.pdf', bytes }, 'email', 's', id); return f.calls[0].args.p_ref as string;
  };
  const first = await refOf(PDF, 'm1');
  assert.match(first, /^[0-9a-f]{64}$/);
  assert.equal(await refOf(PDF, 'm1'), first);
  assert.notEqual(await refOf(PDF, 'm2'), first);
  assert.notEqual(await refOf(Buffer.from('%PDF-other'), 'm1'), first);
});

test('reads the message id from both mail providers', () => {
  assert.equal(parse({ MessageID: 'pm-1', From: 'a@example.com' }).id, 'pm-1');
  assert.equal(parse({ type: 'email.received', data: { email_id: 're-1', attachments: [] } }).id, 're-1');
});
