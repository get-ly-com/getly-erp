// The plan charges and refunds against a pretend Stripe and a pretend database. Nothing leaves this computer.
const { test, beforeEach } = require('node:test');
const assert = require('node:assert/strict');

process.env.STRIPE_SECRET_KEY = 'sk_test_pretend';
const T = 'tenant-1';
let stripe; let db;

// ---- Pretend database: the rules of migration 9500 in short (the real ones are tested in supabase/tests/9500)
const freshDb = () => ({ status: 'quoted', price: 10000, discount: 0, credit: 0, paidThrough: null, last: null, charges: new Map(), refunds: [], saved: [], months: 0, currency: 'usd' });
const nextOf = () => {
  const own = db.charges.get(db.last);
  const credit = db.credit + (own && ['pending', 'failed'].includes(own.status) ? own.credit_cents : 0);
  const used = Math.min(credit, db.price - db.discount);
  return { price_cents: db.price, discount_cents: db.discount, credit_cents: used, total_cents: db.price - db.discount - used, currency: db.currency };
};
const linesOf = ({ status, ...rest }) => JSON.stringify(rest);
const FUNCTIONS = {
  plan_billing_info: () => {
    const c = db.charges.get(db.last);
    return { customer: 'cus_1', status: db.status, amount_cents: db.price, currency: db.currency, paid_through: db.paidThrough, quoted_at: 'q', last_invoice: db.last,
      last_invoice_credited: c?.status === 'paid', last_invoice_void: c?.status === 'void', last_total_cents: c?.total_cents,
      last_invoice_current: Boolean(c) && linesOf(c) === linesOf(nextOf()), charges: db.charges.size };
  },
  plan_billing_prepare: ({ p_invoice }) => {
    const old = db.charges.get(p_invoice);
    if (old) { if (old.status !== 'pending') throw new Error('That invoice was already used'); return old; }
    const next = nextOf();
    db.charges.set(p_invoice, { ...next, status: 'pending' }); db.credit -= next.credit_cents; db.last = p_invoice;
    return next;
  },
  plan_billing_void: ({ p_invoice }) => {
    const c = db.charges.get(p_invoice);
    if (!['pending', 'failed'].includes(c?.status)) return;
    db.charges.set(p_invoice, { ...c, status: 'void' }); db.credit += c.credit_cents;
  },
  plan_billing_record: ({ p_status, p_invoice, p_error }) => {
    const c = db.charges.get(p_invoice);
    db.saved.push([p_status, p_invoice, p_error]);
    if (p_status === 'failed' && ['paid', 'void'].includes(c?.status)) return { status: db.status };
    if (p_status === 'paid' && c?.status !== 'paid' && db.status !== 'cancelled') { db.months += 1; db.status = 'active'; db.paidThrough = new Date(Date.now() + 30 * 864e5).toISOString(); }
    if (p_status === 'failed') db.status = 'past_due';
    if (c) db.charges.set(p_invoice, { ...c, status: p_status });
    return { status: db.status };
  },
  plan_billing_lapse: () => [],
  plan_billing_to_void: () => (db.status === 'cancelled' ? [...db.charges].filter(([, c]) => c.status !== 'void' && c.status !== 'paid').map(([invoice]) => ({ tenant_id: T, invoice })) : []),
  plan_billing_due: () => (db.status === 'cancelled' ? [] : [{ tenant_id: T }]),
  plan_billing_unsure: () => (db.status === 'quoted' ? [...db.charges].filter(([, c]) => c.status === 'pending').map(([invoice]) => ({ tenant_id: T, invoice })) : []),
  plan_refunds_due: () => db.refunds.filter((r) => ['waiting', 'sent'].includes(r.status)).map((r) => ({ ...r })),
  plan_refund_record: ({ p_refund, p_status, p_stripe, p_error }) => {
    const r = db.refunds.find((x) => x.id === p_refund);
    if (p_status !== 'waiting') r.status = p_status;
    if (p_stripe) r.stripe_refund = p_stripe;
    r.error = p_error;
  },
  plan_refund_approval: ({ p_refund, p_approval, p_url }) => Object.assign(db.refunds.find((x) => x.id === p_refund), { approval: p_approval, error: null, ...(p_url && { approval_url: p_url }) }) && null
};
const client = { rpc: async (name, args) => { try { return { data: FUNCTIONS[name](args) ?? null }; } catch (error) { return { error }; } } };
require.cache[require.resolve('./svc-client')] = { exports: { svcClient: () => ({ schema: () => client }) } };

// ---- Pretend Stripe: drafts, lines, paying, cancelling, refunds, and repeated requests answered from memory
const freshStripe = () => ({ made: 0, invoices: new Map(), refunds: [], seen: new Map(), approvals: new Map(), needsApproval: false, calls: [], card: 'good', fail: null, charged: 0, balance: 0 });
const no = (message, code, type = 'invalid_request_error', status = 400) => ({ status, body: { error: { message, code, type } } });
const askApproval = () => {
  const id = `apreq_test_${stripe.approvals.size + 1}`;
  stripe.approvals.set(id, { id, status: 'requires_review', dashboard_url: `https://dashboard.stripe.com/approvals/${id}` });
  return { status: 403, body: { error: { type: 'invalid_request_error', code: 'approval_required', message: 'This action requires human approval. GET /v2/core/approval_requests', approval_request_id: id } } };
};
const ROUTES = [
  ['POST', /^\/invoices$/, (m, p) => {
    const inv = { id: `in_${stripe.made += 1}`, status: 'draft', total: 0, currency: p.currency, metadata: { product: p['metadata[product]'], erpjoy_tenant_id: p['metadata[erpjoy_tenant_id]'] } };
    stripe.invoices.set(inv.id, inv); return inv;
  }],
  ['POST', /^\/invoiceitems$/, (m, p) => { const inv = stripe.invoices.get(p.invoice); if (inv.status !== 'draft') return no('Not a draft'); inv.total += Number(p.amount); return { id: 'ii' }; }],
  ['POST', /^\/invoices\/(\w+)\/finalize$/, (m) => { const inv = stripe.invoices.get(m[1]); inv.amount_due = Math.max(inv.total + stripe.balance, 0); inv.status = inv.amount_due > 0 ? 'open' : 'paid'; return inv; }],
  ['POST', /^\/invoices\/(\w+)\/pay$/, (m) => {
    const inv = stripe.invoices.get(m[1]);
    if (inv.status !== 'open') return no('Not open');
    if (stripe.card !== 'good') return no('Your card was declined.', 'card_declined', 'card_error', 402);
    inv.status = 'paid'; inv.payment_intent = `pi_${inv.id}`; stripe.charged += inv.amount_due; return inv;
  }],
  ['POST', /^\/invoices\/(\w+)\/void$/, (m) => { const inv = stripe.invoices.get(m[1]); if (inv.status === 'paid') return no('Already paid'); inv.status = 'void'; return inv; }],
  ['DELETE', /^\/invoices\/(\w+)$/, (m) => { stripe.invoices.delete(m[1]); return { deleted: true }; }],
  ['GET', /^\/invoices\/(\w+)$/, (m) => stripe.invoices.get(m[1]) || no('No such invoice', 'resource_missing')],
  ['GET', /^\/invoice_payments$/, () => ({ data: [{ payment: { type: 'payment_intent', payment_intent: 'pi_new' } }] })],
  ['GET', /^\/refunds$/, (m, p) => ({ data: stripe.refunds.filter((r) => r.payment_intent === p.payment_intent) })],
  ['GET', /^\/refunds\/(\w+)$/, (m) => stripe.refunds.find((r) => r.id === m[1])],
  ['GET', /^\/v2\/core\/approval_requests\/(\w+)$/, (m) => stripe.approvals.get(m[1])],
  ['POST', /^\/refunds$/, (m, p) => {
    if (stripe.needsApproval) return askApproval();
    const made = { id: `re_${stripe.refunds.length + 1}`, status: stripe.refundStatus || 'succeeded', amount: Number(p.amount), payment_intent: p.payment_intent, metadata: { erpjoy_refund_id: p['metadata[erpjoy_refund_id]'] } };
    stripe.refunds.push(made); return made;
  }]
];
global.fetch = async (url, { method, headers, body }) => {
  const u = new URL(url); const path = u.pathname.replace('/v1', '');
  stripe.calls.push(`${method} ${path}`);
  const planned = stripe.fail?.(method, path, 'before');
  if (planned) return answer(planned);
  const key = headers['Idempotency-Key'];
  if (key && stripe.seen.has(key)) return answer(stripe.seen.get(key));
  const [, pattern, run] = ROUTES.find(([m, re]) => m === method && re.test(path));
  const result = structuredClone(run(path.match(pattern), Object.fromEntries(body || u.searchParams)));
  if (key) stripe.seen.set(key, result);
  const lost = stripe.fail?.(method, path, 'after');
  if (lost) throw new Error('The connection was lost');
  return answer(result);
};
const answer = (r) => (r.body !== undefined ? { ok: false, status: r.status, json: async () => r.body } : { ok: true, status: 200, json: async () => structuredClone(r) });
// Goes wrong the first time only
const once = (method, pattern, when, result = true) => { let done = false; return (m, p, w) => { if (done || m !== method || !pattern.test(p) || w !== when) return null; done = true; return result; }; };

const { chargeMonth, runPlanCharges } = require('./plan-billing');
const { runRefunds } = require('./plan-refunds');
const quiet = console.error;
beforeEach(() => { stripe = freshStripe(); db = freshDb(); console.error = () => {}; });
test.after(() => { console.error = quiet; });

test('charges the price less discount and credit', async () => {
  db.discount = 2000; db.credit = 3000;
  await chargeMonth(T);
  assert.equal(stripe.charged, 5000); assert.equal(db.credit, 0); assert.equal(db.months, 1);
});

test('a payment covered by discount and credit is free and still gives the month', async () => {
  db.discount = 4000; db.credit = 9000;
  await chargeMonth(T);
  assert.equal(stripe.charged, 0); assert.equal(db.credit, 3000); assert.equal(db.months, 1);
  assert.ok(!stripe.calls.some((c) => c.endsWith('/pay')));
});

test('two charges at the same moment take one payment', async () => {
  await Promise.all([chargeMonth(T), chargeMonth(T), runPlanCharges()]);
  assert.equal(stripe.charged, 10000); assert.equal(db.months, 1); assert.equal(db.status, 'active');
});

test('a declined card is tried again on the same invoice', async () => {
  db.credit = 1000; stripe.card = 'bad';
  await chargeMonth(T);
  assert.equal(db.status, 'past_due'); assert.equal(db.credit, 0);
  stripe.card = 'good';
  await chargeMonth(T);
  assert.equal(stripe.invoices.size, 1); assert.equal(stripe.charged, 9000); assert.equal(db.months, 1);
});

test('new credit after a declined card means a new invoice, and the old one is cancelled', async () => {
  stripe.card = 'bad'; await chargeMonth(T);
  stripe.card = 'good'; db.credit = 2500; await chargeMonth(T);
  assert.equal(stripe.invoices.get('in_1').status, 'void');
  assert.equal(stripe.charged, 7500); assert.equal(db.credit, 0); assert.equal(db.months, 1);
});

for (const [what, path, when] of [['the invoice', /^\/invoices$/, 'after'], ['a line', /^\/invoiceitems$/, 'after'], ['finalizing', /finalize$/, 'after'], ['paying', /pay$/, 'after']]) {
  test(`a connection lost at ${what} never charges twice`, async () => {
    db.credit = 3000; stripe.fail = once('POST', path, when);
    await chargeMonth(T).catch(() => null);
    if (db.months === 0) await chargeMonth(T);
    assert.equal(stripe.charged, 7000); assert.equal(db.credit, 0); assert.equal(db.months, 1);
  });
}

test('a run that fails just after the payment does not make the company overdue', async () => {
  db.status = 'active'; db.paidThrough = new Date(Date.now() - 1000).toISOString();
  const real = FUNCTIONS.plan_billing_prepare;
  FUNCTIONS.plan_billing_prepare = () => { db.paidThrough = new Date(Date.now() + 864e5).toISOString(); throw new Error('No payment is due'); };
  try { await runPlanCharges(); } finally { FUNCTIONS.plan_billing_prepare = real; }
  assert.equal(db.status, 'active'); assert.deepEqual(db.saved, []);
});

test('an invoice with the wrong total is never charged', async () => {
  const run = ROUTES[1][2]; ROUTES[1][2] = (m, p) => { stripe.invoices.get(p.invoice).total += 99999; return { id: 'ii' }; };
  try { await assert.rejects(chargeMonth(T), /did not add up/); } finally { ROUTES[1][2] = run; }
  assert.equal(stripe.charged, 0); assert.equal(db.charges.get('in_1').status, 'void');
});

test('the open invoice of a stopped plan is cancelled and its credit comes back', async () => {
  db.credit = 1000; stripe.card = 'bad'; await chargeMonth(T); db.status = 'cancelled';
  await runPlanCharges();
  assert.equal(stripe.invoices.get('in_1').status, 'void'); assert.equal(db.credit, 1000); assert.equal(stripe.charged, 0);
});

test('a crash between deleting a draft and saving that does not block charging', async () => {
  db.credit = 1000; stripe.fail = once('POST', /^\/invoiceitems$/, 'before', no('Try later', undefined, 'api_error', 500));
  await chargeMonth(T).catch(() => null);
  const real = FUNCTIONS.plan_billing_void; let failed = false;
  FUNCTIONS.plan_billing_void = (a) => { if (!failed) { failed = true; throw new Error('The database was away'); } return real(a); };
  try { await assert.rejects(chargeMonth(T)); await chargeMonth(T); } finally { FUNCTIONS.plan_billing_void = real; }
  assert.equal(stripe.charged, 9000); assert.equal(db.months, 1); assert.equal(db.credit, 0);
});

test('a plan stopped after the run began is not charged', async () => {
  stripe.card = 'bad'; await chargeMonth(T); stripe.card = 'good'; db.status = 'cancelled';
  await chargeMonth(T);
  assert.equal(stripe.charged, 0); assert.equal(db.months, 0); assert.equal(stripe.invoices.get('in_1').status, 'void');
});

test('a plan stopped while the invoice is being made is not charged', async () => {
  stripe.fail = (m, p, w) => { if (/finalize$/.test(p) && w === 'before') db.status = 'cancelled'; return null; };
  await chargeMonth(T);
  assert.equal(stripe.charged, 0); assert.equal(db.months, 0); assert.equal(db.charges.get('in_1').status, 'void');
});

test('an old balance at Stripe never changes what is charged', async () => {
  stripe.balance = 1000;
  await assert.rejects(chargeMonth(T), /did not add up/);
  assert.equal(stripe.charged, 0); assert.equal(stripe.invoices.get('in_1').status, 'void');
});

test('a first payment whose result was lost still gives its month, without another charge', async () => {
  const real = FUNCTIONS.plan_billing_record; FUNCTIONS.plan_billing_record = () => { throw new Error('The database was away'); };
  try { await assert.rejects(chargeMonth(T)); } finally { FUNCTIONS.plan_billing_record = real; }
  assert.equal(db.months, 0);
  await runPlanCharges();
  assert.equal(db.months, 1); assert.equal(stripe.charged, 10000);
});

test('the company reads the bank\u2019s answer, but no technical errors', async () => {
  stripe.card = 'bad'; await chargeMonth(T);
  assert.equal(db.saved.at(-1)[2], 'Your card was declined.');
  stripe.fail = once('POST', /pay$/, 'before', no('No such key sk_test_x', undefined, 'invalid_request_error')); await chargeMonth(T);
  assert.doesNotMatch(db.saved.at(-1)[2], /key/);
});

// ---- Refunds
const paidWithRefund = async (more = {}) => { await chargeMonth(T); db.refunds = [{ id: 'r1', tenant_id: T, invoice: db.last, amount_cents: 4000, currency: 'usd', status: 'waiting', stripe_refund: null, ...more }]; };

test('sends a refund once', async () => {
  await paidWithRefund(); await runRefunds(); await runRefunds();
  assert.equal(db.refunds[0].status, 'done'); assert.deepEqual(stripe.refunds.map((r) => [r.amount, r.payment_intent]), [[4000, 'pi_in_1']]);
});

test('a lost answer does not refund twice, even when Stripe forgot the request', async () => {
  await paidWithRefund(); stripe.fail = once('POST', /^\/refunds$/, 'after');
  await runRefunds();
  assert.equal(db.refunds[0].status, 'waiting'); assert.match(db.refunds[0].error, /lost/);
  stripe.seen.clear(); await runRefunds();
  assert.equal(db.refunds[0].status, 'done'); assert.equal(stripe.refunds.length, 1);
});

test('follows a refund that takes time, also when it fails in the end', async () => {
  await paidWithRefund(); stripe.refundStatus = 'pending'; await runRefunds();
  assert.equal(db.refunds[0].status, 'sent');
  Object.assign(stripe.refunds[0], { status: 'failed', failure_reason: 'expired_or_canceled_card' }); await runRefunds();
  assert.equal(db.refunds[0].status, 'failed'); assert.match(db.refunds[0].error, /expired/);
});

test('a refund Stripe refuses has failed', async () => {
  await paidWithRefund(); stripe.fail = once('POST', /^\/refunds$/, 'before', no('Charge has already been refunded.', 'charge_already_refunded'));
  await runRefunds();
  assert.equal(db.refunds[0].status, 'failed');
});

for (const [what, reply] of [['a key without permission', no('The provided key does not have the required permissions', undefined, 'invalid_request_error', 403)],
  ['too many calls', no('Too many requests', 'rate_limit', 'invalid_request_error', 429)], ['the same request still running elsewhere', no('Another request is in progress', 'idempotency_key_in_use', 'invalid_request_error', 409)], ['Stripe being down', { status: 500, body: null }], ['an unreadable answer', { status: 404, body: null }]]) {
  test(`${what} leaves the refund waiting, with the reason`, async () => {
    await paidWithRefund(); stripe.fail = once('POST', /^\/refunds$/, 'before', reply); await runRefunds();
    assert.equal(db.refunds[0].status, 'waiting'); assert.ok(db.refunds[0].error);
    await runRefunds(); assert.equal(db.refunds[0].status, 'done');
  });
}

test('never refunds an invoice of another company', async () => {
  await paidWithRefund({ tenant_id: 'tenant-2' }); await runRefunds();
  assert.equal(db.refunds[0].status, 'failed'); assert.equal(stripe.refunds.length, 0);
});

test('finds the payment where newer Stripe versions keep it', async () => {
  await paidWithRefund(); delete stripe.invoices.get('in_1').payment_intent; await runRefunds();
  assert.equal(stripe.refunds[0].payment_intent, 'pi_new');
});

// ---- Refunds a person has to approve at Stripe
const heldRefund = async () => { await paidWithRefund(); stripe.needsApproval = true; await runRefunds(); };
const decide = (status) => { stripe.approvals.get('apreq_test_1').status = status; stripe.seen.clear(); };
const refundsAsked = () => stripe.calls.filter((c) => c === 'POST /refunds').length;

test('a refund that needs approval waits with a link, and is asked for once', async () => {
  await heldRefund(); stripe.seen.clear(); await runRefunds(); await runRefunds();
  const [r] = db.refunds;
  assert.deepEqual([r.status, r.approval, r.approval_url, r.error], ['waiting', 'apreq_test_1', 'https://dashboard.stripe.com/approvals/apreq_test_1', null]);
  assert.equal(refundsAsked(), 1); assert.equal(stripe.approvals.size, 1);
});

test('an approved refund is found and finished, without asking again', async () => {
  await heldRefund(); decide('succeeded');
  stripe.refunds.push({ id: 're_9', status: 'succeeded', amount: 4000, payment_intent: 'pi_in_1', metadata: { erpjoy_refund_id: 'r1' } });
  await runRefunds();
  assert.equal(db.refunds[0].status, 'done'); assert.equal(db.refunds[0].stripe_refund, 're_9'); assert.equal(refundsAsked(), 1);
});

for (const [status, says] of [['rejected', /turned down/], ['canceled', /cancelled/], ['expired', /in time/], ['failed', /could not make/]]) {
  test(`a request that is ${status} at Stripe ends the refund`, async () => {
    await heldRefund(); decide(status); await runRefunds(); await runRefunds();
    assert.equal(db.refunds[0].status, 'failed'); assert.match(db.refunds[0].error, says);
    assert.equal(refundsAsked(), 1); assert.equal(stripe.refunds.length, 0);
  });
}

test('a held refund is not given up for another error, because it can still be approved', async () => {
  await heldRefund(); stripe.fail = once('GET', /^\/invoices\//, 'before', no('No such invoice', 'resource_missing', 'invalid_request_error', 404)); await runRefunds();
  assert.equal(db.refunds[0].status, 'waiting'); assert.match(db.refunds[0].error, /No such invoice/);
});

test('an answer we do not know is shown as it is, not as approved', async () => {
  await heldRefund(); decide('something_new'); await runRefunds();
  assert.equal(db.refunds[0].status, 'waiting'); assert.match(db.refunds[0].error, /something_new/); assert.doesNotMatch(db.refunds[0].error, /was approved/);
});

test('approved but not visible yet keeps waiting and never asks twice', async () => {
  await heldRefund(); decide('succeeded'); await runRefunds(); await runRefunds();
  assert.equal(db.refunds[0].status, 'waiting'); assert.match(db.refunds[0].error, /can’t see the refund/); assert.equal(refundsAsked(), 1);
});

for (const [what, reply] of [['is away', { status: 500, body: null }], ['does not know the request', no('No such approval request', 'resource_missing', 'invalid_request_error', 404)]]) {
  test(`when Stripe ${what}, the held refund keeps waiting and its request is remembered`, async () => {
    stripe.fail = once('GET', /approval_requests/, 'before', reply); await heldRefund();
    assert.equal(db.refunds[0].status, 'waiting'); assert.equal(db.refunds[0].approval, 'apreq_test_1'); assert.ok(db.refunds[0].error);
    stripe.seen.clear(); await runRefunds();
    assert.equal(db.refunds[0].error, null); assert.ok(db.refunds[0].approval_url); assert.equal(refundsAsked(), 1);
  });
}
