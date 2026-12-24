import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { fullSetupPath, refCode, refForNewCompany, signUpPath, startPath } from '@/lib/partnerRef';
import { type MoneyRow, lineStatus, total } from '@/lib/partnerMoney';

const page = (path: string) => new URL(`../pages${path}.tsx`, import.meta.url);

test('a partner link opens a sign-up page that exists, with the code', () => {
  assert.equal(signUpPath('AB12cd34'), '/login?mode=signup&ref=ab12cd34');
  assert.ok(existsSync(page(signUpPath('ab12cd34').split('?')[0])));
  assert.ok(existsSync(page(startPath('ab12cd34').split('?')[0])));
  assert.doesNotMatch(readFileSync(page('/p/[code]'), 'utf8'), /auth\/signup/);
});

test('a broken or hostile code is dropped, and sign-up still works', () => {
  for (const bad of [undefined, '', 'short', 'ab12cd345', '//evil.co', 'ab12&x=1', ['ab12cd34']]) {
    assert.equal(refCode(bad), null);
    assert.equal(signUpPath(bad), '/login?mode=signup');
  }
});

test('the code is kept beside the audit choice', () => {
  assert.equal(startPath('ab12cd34', true), '/start?audit=1&ref=ab12cd34');
  assert.equal(startPath(null), '/start');
});

test('the longer setup keeps the code too', () => {
  assert.equal(fullSetupPath('ab12cd34'), '/onboarding?ref=ab12cd34');
  assert.equal(fullSetupPath(undefined), '/onboarding');
  for (const path of ['/start', '/onboarding']) assert.match(readFileSync(page(path), 'utf8'), /creditPartner\(id, partner\)/);
});

test('the code comes back from the account when the email is opened on another device', () => {
  assert.equal(refForNewCompany('', { partner_ref: 'ab12cd34' }), 'ab12cd34');
  assert.equal(refForNewCompany('?ref=zz99zz99', { partner_ref: 'ab12cd34' }), 'zz99zz99');
  assert.equal(refForNewCompany('', null), null);
});

test('a second company added later is not the partner’s', () => {
  assert.equal(refForNewCompany('?new=1', { partner_ref: 'ab12cd34' }), null);
});

test('each commission line says where the money is', () => {
  const now = new Date('2027-01-10T00:00:00Z');
  const line = (status: 'accrued' | 'approved' | 'paid' | 'clawed_back', payable_at: string) => lineStatus({ status, payable_at, amount: 20 }, now);
  assert.match(line('accrued', '2027-01-20T12:00:00Z'), /^Held until .*2027/);
  assert.equal(line('accrued', '2027-01-09T00:00:00Z'), 'Ready to pay out');
  assert.equal(line('approved', '2027-01-09T00:00:00Z'), 'In a payout');
  assert.equal(line('paid', '2027-01-09T00:00:00Z'), 'Paid');
  assert.equal(line('clawed_back', '2027-01-20T00:00:00Z'), 'Cancelled');
  assert.equal(lineStatus({ status: 'accrued', payable_at: '2027-01-09T00:00:00Z', amount: 0 }, now), 'No commission');
  assert.equal(lineStatus({ status: 'accrued', payable_at: '2027-01-09T00:00:00Z', amount: -15 }, now), 'Comes off the next payout');
  assert.equal(lineStatus({ status: 'paid', payable_at: '2027-01-09T00:00:00Z', amount: -15 }, now), 'Taken off a payout');
});

test('currencies are listed side by side, never added together', () => {
  const row = (currency: string, held: number): MoneyRow => ({ currency, held, ready: 0, in_payout: 0, paid: 0 });
  const text = total([row('USD', 20), row('EUR', 60), row('GBP', 0)], (r) => r.held);
  assert.match(text, /20/); assert.match(text, /60/); assert.match(text, / and /); assert.doesNotMatch(text, /80|£/);
  assert.match(total([], (r) => r.held), /0/);
  assert.match(total([row('USD', -15)], (r) => r.held), /-.*15/);   // owed back is shown, not hidden
});
