import assert from 'node:assert/strict';
import test from 'node:test';
import { EMPTY_CODE, codeLasts, codeLeft, codeState, codeToSave, codeWorth, creditProblems, planCodeProblems, refundProblems, refundView, toCents, whatCameOff } from '../lib/planMoney.ts';

const TODAY = '2026-12-24';
const good = { ...EMPTY_CODE, code: 'WELCOME20', value: '20' };

test('reads amounts exactly, and refuses what could be read two ways', () => {
  assert.deepEqual(['49', ' 49.5', '0.29', '1234567.89', '0'].map(toCents), [4900, 4950, 29, 123456789, 0]);
  for (const bad of ['', '12,50', '1,250', '-5', '1.234', '1e3', 'abc', '99999999']) assert.equal(toCents(bad), null, bad);
});

test('a refund is more than nothing, at most what is left, and has a reason', () => {
  const charge = { refundable_cents: 5000, currency: 'usd' };
  assert.deepEqual(refundProblems({ amount: '50.00', reason: 'Asked for it' }, charge), {});
  for (const amount of ['50.01', '0', '', '-1']) assert.ok(refundProblems({ amount, reason: 'Asked for it' }, charge).amount, amount);
  assert.match(refundProblems({ amount: '60', reason: 'ok' }, charge).amount, /50\.00/);
  assert.ok(refundProblems({ amount: '5', reason: '  a ' }, charge).reason);
});

test('credit stays within 12 months of the price, and only what is there can be taken back', () => {
  const company = { amount_cents: 1000, credit_cents: 2000, currency: 'usd' };
  assert.deepEqual(creditProblems({ kind: 'give', amount: '100', reason: 'Sorry' }, company), {});
  assert.ok(creditProblems({ kind: 'give', amount: '100.01', reason: 'Sorry' }, company).amount);
  assert.deepEqual(creditProblems({ kind: 'take', amount: '20', reason: 'Typo' }, company), {});
  assert.ok(creditProblems({ kind: 'take', amount: '20.01', reason: 'Typo' }, company).amount);
});

test('checks a new code', () => {
  assert.deepEqual(planCodeProblems(good, TODAY, false), {});
  const wrong = (more: Partial<typeof good>, field: string) => assert.ok(planCodeProblems({ ...good, ...more }, TODAY, false)[field], field);
  wrong({ code: 'ab' }, 'code'); wrong({ code: 'HAS SPACE' }, 'code'); wrong({ value: '0' }, 'value'); wrong({ value: '101' }, 'value'); wrong({ value: '12.5' }, 'value');
  wrong({ kind: 'amount', value: '0.99' }, 'value'); wrong({ kind: 'amount', value: '5', currency: 'US' }, 'currency');
  wrong({ payments: '0' }, 'payments'); wrong({ payments: '37' }, 'payments'); wrong({ value: '100', lasts: 'every' }, 'lasts');
  wrong({ last_day: '2026-12-23' }, 'last_day'); wrong({ max_companies: '0' }, 'max_companies'); wrong({ note: 'x'.repeat(301) }, 'note');
});

test('a code that exists only checks what can still change', () => {
  assert.deepEqual(planCodeProblems({ ...EMPTY_CODE, value: 'x' }, TODAY, true), {});
  assert.ok(planCodeProblems({ ...EMPTY_CODE, max_companies: 'x' }, TODAY, true).max_companies);
});

test('sends either a percentage or an amount with its currency', () => {
  assert.deepEqual(codeToSave({ ...good, code: ' welcome20 ' }), { code: 'WELCOME20', percent: 20, payments: 3, last_day: null, max_companies: null, only_tenant: null, note: null });
  const fixed = codeToSave({ ...good, kind: 'amount', value: '5', currency: 'AED', lasts: 'every' });
  assert.equal(fixed.amount_cents, 500); assert.equal(fixed.currency, 'aed'); assert.equal(fixed.payments, null); assert.ok(!('percent' in fixed));
});

test('says what a code is worth and whether it still works', () => {
  assert.equal(codeWorth({ percent: 20, amount_cents: null, currency: null }), '20% off');
  assert.match(codeWorth({ percent: null, amount_cents: 500, currency: 'usd' }), /5\.00 off/);
  assert.deepEqual([null, 1, 3].map(codeLasts), ['every payment', 'one payment', '3 payments']);
  assert.deepEqual([null, 1, 2].map(codeLeft), ['every payment', '1 more payment', '2 more payments']);
  const c = { active: true, last_day: TODAY, max_companies: 2, used: 1 };
  assert.deepEqual([c, { ...c, active: false }, { ...c, last_day: '2026-12-23' }, { ...c, used: 2 }].map((x) => codeState(x, TODAY)), ['on', 'stopped', 'ended', 'full']);
});

test('explains what came off a payment', () => {
  assert.match(whatCameOff({ price_cents: 12000, discount_cents: 2400, credit_cents: 1000, currency: 'usd' }), /120\.00 less .*24\.00 discount and .*10\.00 credit/);
  assert.equal(whatCameOff({ price_cents: 12000, discount_cents: 0, credit_cents: 0, currency: 'usd' }), '');
});

test('a refund says in plain words what it waits for', () => {
  const url = 'https://dashboard.stripe.com/x';
  assert.deepEqual(refundView({ status: 'waiting', error: null, approval_url: url }), { text: 'Needs approval in Stripe', badge: 'pending', note: 'Nothing is refunded until someone approves it. Stripe cancels the request after about a day.', link: url });
  assert.equal(refundView({ status: 'waiting', error: null, approval_url: null }).text, 'Waiting for Stripe');
  const stuck = refundView({ status: 'waiting', error: 'No answer', approval_url: url });
  assert.equal(stuck.link, url); assert.match(stuck.note, /Trying again.*No answer/);
  assert.deepEqual(refundView({ status: 'failed', error: 'It was turned down in Stripe.', approval_url: url }), { text: 'Refund failed', badge: 'failed', note: 'It was turned down in Stripe.', link: null });
  assert.equal(refundView({ status: 'done', error: null, approval_url: url }).link, null);
});
