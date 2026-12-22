import test from 'node:test';
import assert from 'node:assert/strict';
import type { CompanyProfit, ProfitReport } from '@/lib/platformCompanies';
import { countsText, missingCosts, sizeText, sortCompanies, spaceProblem, unitCostProblem } from '@/lib/platformCompanies';

const company = (over: Partial<CompanyProfit> = {}): CompanyProfit => ({
  id: '1', name: 'A', plan: 'free', revenue: 0, ai_cost: 0, emails: 0, texts: 0, whatsapps: 0, messages_cost: 0,
  bytes: 0, space_limit: 5 * 1024 ** 3, storage_cost: 0, actions: 0, shared_cost: 0, profit: 0, ...over
});
const report = (over: Partial<ProfitReport> = {}): ProfitReport => ({ days: 30, environment: 'live', rates: {}, shared_month: '2026-11', companies: [], ...over });

test('asks only for costs that someone actually used', () => {
  assert.deepEqual(missingCosts(report({ companies: [company()] })), []);
  assert.deepEqual(missingCosts(report({ companies: [company({ emails: 3 })] })), ['the cost of one email']);
  assert.deepEqual(missingCosts(report({ companies: [company({ emails: 3 })], rates: { email: 0 } })), []);
  assert.equal(missingCosts(report({ shared_month: null }))[0], 'one month of hosting costs, under Our costs');
});

test('biggest loss first, and unknown profits last', () => {
  const rows = [company({ name: 'Unknown', profit: null }), company({ name: 'Gain', profit: 5 }), company({ name: 'Loss', profit: -9 })];
  assert.deepEqual(sortCompanies(rows, 'loss').map((c) => c.name), ['Loss', 'Gain', 'Unknown']);
  assert.equal(rows[0].name, 'Unknown', 'the list passed in is not changed');
});

test('sizes read naturally', () => {
  assert.equal(sizeText(0), '0');
  assert.equal(sizeText(10), '1 KB');
  assert.equal(sizeText(1.5 * 1024 ** 3), '1.5 GB');
});

test('sizes and costs are checked before sending', () => {
  assert.ok(spaceProblem('') && spaceProblem('0') && spaceProblem('10001') && spaceProblem('abc'));
  assert.equal(spaceProblem('0.5'), null);
  assert.ok(unitCostProblem('-1') && unitCostProblem('x') && unitCostProblem('1000'));
  assert.equal(unitCostProblem(''), null);
  assert.equal(unitCostProblem('0.0004'), null);
});

test('says what was added, and when nothing was', () => {
  assert.equal(countsText({ items: 2, tax_rates: 1, roles: 0 }), '1 tax rates · 2 items, with no stock');
  assert.equal(countsText({}), 'nothing new');
});
