// node tests/whatsapp-signature.test.mjs — the webhook's X-Hub-Signature-256 rule (mirrors lib/waServer.ts)
import { createHmac, timingSafeEqual } from 'node:crypto';
import assert from 'node:assert/strict';

const same = (a, b) => { const x = Buffer.from(a || ''), y = Buffer.from(b || ''); return x.length > 0 && x.length === y.length && timingSafeEqual(x, y); };
const valid = (raw, header, secret) => !!secret && !!header && header.startsWith('sha256=') && same(header, 'sha256=' + createHmac('sha256', secret).update(raw).digest('hex'));

const secret = 'app-secret';
const body = Buffer.from(JSON.stringify({ entry: [{ changes: [{ value: { messages: [{ text: { body: 'hello' } }] } }] }] }));
const good = 'sha256=' + createHmac('sha256', secret).update(body).digest('hex');
const cases = [
  ['accepts a correct signature', valid(body, good, secret), true],
  ['rejects a missing signature', valid(body, undefined, secret), false],
  ['rejects a wrong secret', valid(body, 'sha256=' + createHmac('sha256', 'other').update(body).digest('hex'), secret), false],
  ['rejects a tampered body', valid(Buffer.from(body.toString().replace('hello', 'STOP')), good, secret), false],
  ['rejects without the sha256= prefix', valid(body, good.slice(7), secret), false],
  ['rejects when no app secret is saved', valid(body, good, ''), false]
];
for (const [name, got, want] of cases) { assert.equal(got, want, name); console.log('ok -', name); }
