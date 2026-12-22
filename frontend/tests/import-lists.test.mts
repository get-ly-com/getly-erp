import { test } from 'node:test';
import assert from 'node:assert/strict';
import { buildExpense, buildLead, expenseKey, settledDateFormat, importAmount, importDate, numberRepeats, readAllPages } from '../lib/importLists.ts';

const from = (row: Record<string, string>) => (key: string) => row[key] || '';
const ACCOUNTS = [{ id: 'a1', code: '6100', name: 'Travel' }, { id: 'a2', code: '6000', name: 'General Expenses' }];

test('amounts: reads both decimal styles', () => {
  const cases: [string, number][] = [['1,234.50', 1234.5], ['$45.00', 45], ['1.234,50', 1234.5], ['12,5', 12.5], ['1,234', 1234], ['12,34,567.00', 1234567],
    ['1234567.89', 1234567.89], ['AED 99', 99], ['Rs. 1,500.00', 1500], ['1 234,50', 1234.5], ["1'234.50", 1234.5], ['US$ 5.00', 5], ['45.00 USD', 45], ['€45', 45], ['45,00 €', 45], ['45.00 DR', 45],
    ['(45.00)', -45], ['$(45.00)', -45], ['(45.00) USD', -45], ['AED (45.00)', -45], ['\u221245.00', -45], ['45.00 CR', -45], ['-$45', -45], ['$-45', -45], ['-45', -45], ['45-', -45], ['0', 0], ['10.5000', 10.5]];
  for (const [text, want] of cases) assert.equal(importAmount(text), want, text);
});

test('amounts: refuses anything that could be read two ways', () => {
  for (const text of ['1.234', '10.500', 'abc', '', '1,2,3', '1.2.3', '12.345,6,7', '5-6', '0,500', '1E+05', '1.5k', '5 mil', '.50', '$.50', 'USD.50', '12 34', '5%']) assert.equal(importAmount(text), null, text);
});

test('dates: follows the chosen order and never rolls over', () => {
  assert.equal(importDate('03/04/2026', 'DD/MM/YYYY'), '2026-04-03');
  assert.equal(importDate('03/04/2026', 'MM/DD/YYYY'), '2026-03-04');
  assert.equal(importDate('2026-04-03T10:00:00Z', 'DD/MM/YYYY'), '2026-04-03');
  assert.equal(importDate('03/04/2026 09:15', 'DD/MM/YYYY'), '2026-04-03');
  assert.equal(importDate('5 Jan 2026', 'DD/MM/YYYY'), '2026-01-05');
  assert.equal(importDate('Jan 5, 2026', 'DD/MM/YYYY'), '2026-01-05');
  assert.equal(importDate('05-Jan-2026', 'DD/MM/YYYY'), '2026-01-05');
  for (const bad of ['31/02/2026', '31 Feb 2026', '45678', 'soon', '13/2026']) assert.equal(importDate(bad, 'DD/MM/YYYY'), null, bad);
});

test('date order: only settled when the dates prove it', () => {
  assert.equal(settledDateFormat(['01/02/2026 08:00', '01/25/2026']), 'MM/DD/YYYY');
  assert.equal(settledDateFormat(['01/02/2026', '25/01/2026']), 'DD/MM/YYYY');
  assert.equal(settledDateFormat(['2026-01-02', '5 Jan 2026', '']), 'YYYY-MM-DD');
  assert.equal(settledDateFormat(['03/04/2026', '05/06/2026']), '');
  assert.equal(settledDateFormat(['13/04/2026', '04/25/2026']), '');
  assert.equal(importDate('03/04/2026', ''), null);
});

test('leads: joins names, falls back to email, refuses bad emails', () => {
  assert.equal(buildLead(from({ first_name: 'Ana', last_name: 'Diaz' })).body.name, 'Ana Diaz');
  assert.equal(buildLead(from({ email: 'A@B.com' })).key, 'a@b.com');
  assert.ok(buildLead(from({ name: 'X', email: 'nope' })).problem);
  assert.ok(buildLead(from({ phone: '1' })).problem);
});

test('expenses: matches the account by code, name or both, and refuses unknown ones', () => {
  const row = { date: '03/04/2026', amount: '12.50', category: 'Taxi', description: 'Airport' };
  for (const account of ['6100', 'travel', '6100 Travel']) assert.equal(buildExpense(from({ ...row, account }), 'DD/MM/YYYY', ACCOUNTS).body.account_id, 'a1');
  assert.equal('account_id' in buildExpense(from(row), 'DD/MM/YYYY', ACCOUNTS).body, false);
  assert.match(buildExpense(from({ ...row, account: 'Yacht' }), 'DD/MM/YYYY', ACCOUNTS).problem!, /Yacht/);
  for (const bad of [{ amount: '-5' }, { amount: '0' }, { amount: '' }, { date: '' }, { amount: '99999999999' }]) assert.ok(buildExpense(from({ ...row, ...bad }), 'DD/MM/YYYY', ACCOUNTS).problem);
});

test('expenses: a saved row gives the same key as the file row that made it', () => {
  const built = buildExpense(from({ date: '03/04/2026', amount: '12.50', category: 'Taxi', description: 'Airport' }), 'DD/MM/YYYY', ACCOUNTS);
  assert.equal(expenseKey({ expense_date: '2026-04-03', amount: '12.5', description: 'Airport', category: 'taxi' }), built.key);
});

test('repeats: importing again skips them, a new third copy is still added', () => {
  const saved = numberRepeats();
  const existing = new Set(['k', 'k'].map(saved));
  const inFile = numberRepeats();
  assert.deepEqual(['k', 'k', 'k'].map(inFile).filter((key) => !existing.has(key)), ['k#3']);
});

test('reading saved rows carries on past the page limit and reports errors', async () => {
  const rows = Array.from({ length: 1201 }, (_, i) => i);
  assert.equal((await readAllPages(async (a, b) => ({ data: rows.slice(a, Math.min(b + 1, a + 500)), error: null }))).length, 1201);
  await assert.rejects(readAllPages(async () => ({ data: null, error: { message: 'no' } })), /no/);
});
