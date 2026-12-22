import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import {
  type AskEntry, countryIn, daysIn, envIn, formatNumber, leversIn, matchQuestion, monthsIn, pageLink, paramsFor,
  pickSchema, readPick, starterQuestions, validateParams, withEnv
} from '@/lib/platformAsk';

// The list of questions as the live database holds it, saved as a file (its migrations are not in this branch)
const ENTRIES: AskEntry[] = JSON.parse(readFileSync(fileURLToPath(new URL('./fixtures/ask-questions.json', import.meta.url)), 'utf8'));
const TODAY = '2026-12-07';
const pick = (q: string) => matchQuestion(q, ENTRIES, TODAY);
const entry = (id: string) => ENTRIES.find((e) => e.id === id)!;

test('the saved list has all 29 questions', () => {
  assert.equal(ENTRIES.length, 29);
  assert.equal(new Set(ENTRIES.map((e) => e.id)).size, 29);
  assert.ok(ENTRIES.every((e) => e.examples.length >= 1));
});

test('the 10 main questions go to the right answer by rules alone', () => {
  const cases: [string, string][] = [
    ['What is the global health of my company?', 'company_health'],
    ['Which are our biggest growth countries?', 'growth_countries'],
    ['Which industries are buying fastest?', 'industries_fastest'],
    ['What is our revenue by country?', 'revenue_by_country'],
    ['Which agents are generating revenue?', 'agents_revenue'],
    ['Which customers are at risk?', 'customers_at_risk'],
    ['Where do we lose sales?', 'where_lose_sales'],
    ['Which modules drive retention?', 'modules_retention'],
    ['Simulate the next 3 years', 'simulate_3y'],
    ['What untapped opportunities do we have?', 'untapped_opportunities']
  ];
  for (const [q, id] of cases) assert.equal(pick(q)?.id, id, q);
});

test('every example stored in the catalog routes back to its own entry', () => {
  const wrong = ENTRIES.flatMap((e) => e.examples.filter((q) => pick(q)?.id !== e.id).map((q) => `${e.id}: "${q}" -> ${pick(q)?.id ?? 'none'}`));
  assert.deepEqual(wrong, []);
});

test('questions outside the catalog get no match (they become gaps, nothing is guessed)', () => {
  for (const q of ['What colour is our logo on Mars?', 'Write me a poem', 'Who is the president?', 'x']) assert.equal(pick(q), null, q);
});

test('a readiness question without a country asks for the country instead of guessing one', () => {
  const m = pick('Are we ready?');
  assert.equal(m?.id, 'country_readiness');
  assert.deepEqual(m?.missing, ['country']);
  const named = pick('Are we ready for Saudi Arabia?');
  assert.equal(named?.id, 'country_readiness');
  assert.equal(named?.params.country, 'SA');
  assert.deepEqual(named?.missing, []);
});

test('only entries present in the catalog can be picked', () => {
  const without = ENTRIES.filter((e) => e.id !== 'mrr_now');
  assert.equal(matchQuestion('What is our MRR?', without, TODAY), null);
});

test('countries are read from names and capital codes, never from words like AI or IT', () => {
  assert.equal(countryIn('revenue in the UAE'), 'AE');
  assert.equal(countryIn('how is Dubai doing'), 'AE');
  assert.equal(countryIn('prospects in GB'), 'GB');
  assert.equal(countryIn('What does AI cost us?'), undefined);
  assert.equal(countryIn('Is IT down? OK'), undefined);
  assert.equal(countryIn('a woman asked'), undefined);
  assert.equal(pick('What does AI cost us?')?.id, 'ai_margin');
  assert.equal(pick('What does AI cost us?')?.params.country, undefined);
  assert.equal(pick('How much revenue from Egypt?')?.id, 'revenue_by_country');
  assert.equal(pick('How much revenue from Egypt?')?.params.country, 'EG');
});

test('periods are read in days and months', () => {
  assert.equal(daysIn('churn in the last 30 days', TODAY), 30);
  assert.equal(daysIn('last 2 weeks', TODAY), 14);
  assert.equal(daysIn('this week', TODAY) !== undefined, true);
  assert.equal(daysIn('no period here', TODAY), undefined);
  assert.equal(monthsIn('last 6 months', TODAY), 6);
  assert.equal(pick('How many customers churned in the last 60 days?')?.params.days, 60);
  assert.equal(pick('Features nobody uses in the last 30 days')?.params.days, '30');
  assert.equal(pick('Features nobody uses')?.params.days, undefined);
});

test('live or test is read only when the question says so', () => {
  assert.equal(envIn('MRR of test companies'), 'test');
  assert.equal(envIn('What is our MRR?'), undefined);
  assert.equal(pick('What is MRR for demo companies?')?.params.env, 'test');
});

test('simulation levers are read from plain words', () => {
  const l = leversIn('What if we hire 2 salespeople, spend $5k a month on marketing and raise prices by 10%?');
  assert.equal(l.sales_reps, 2);
  assert.equal(l.marketing_usd_month, 5000);
  assert.equal(l.price_change_pct, 10);
  assert.equal(leversIn('cut prices by 20%').price_change_pct, -20);
  const m = pick('What if we hire 2 salespeople and get 500 leads a month?');
  assert.equal(m?.id, 'simulate_3y');
  assert.equal(m?.params.sales_reps, 2);
  assert.equal(m?.params.agent_leads_month, 500);
});

test('parameters are checked against the entry: unknown dropped, bad refused, numbers clamped', () => {
  const r = validateParams(entry('churn').params, { env: 'test', days: '5000', country: 'AE', sql: 'drop table x' });
  assert.deepEqual(r.params, { env: 'test', days: 730 });
  assert.deepEqual(r.dropped.sort(), ['country', 'sql']);
  assert.deepEqual(r.errors, []);
  assert.equal(validateParams(entry('churn').params, { env: 'prod' }).errors.length, 1);
  assert.equal(validateParams(entry('churn').params, { days: '1; select 1' }).errors.length, 1);
  assert.equal(validateParams(entry('prospects').params, { country: 'United Arab Emirates' }).errors.length, 1);
  assert.equal(validateParams(entry('unused_features').params, { days: '45' }).errors.length, 1);
  assert.deepEqual(validateParams(entry('mrr_now').params, 'not an object').params, {});
  assert.deepEqual(paramsFor(entry('cash_runway'), 'cash in the UAE last 30 days', TODAY), {});
});

test('the screen environment applies only when the question did not name one', () => {
  assert.deepEqual(withEnv(entry('mrr_now'), {}, 'test'), { env: 'test' });
  assert.deepEqual(withEnv(entry('mrr_now'), { env: 'live' }, 'test'), { env: 'live' });
  assert.deepEqual(withEnv(entry('cash_runway'), {}, 'test'), {});
});

test('the AI form only allows catalog ids and known parameters, and its reply is read strictly', () => {
  const schema = pickSchema(ENTRIES) as any;
  assert.deepEqual(schema.properties.id.enum.slice(-1), ['none']);
  assert.equal(schema.properties.id.enum.length, 30);
  assert.equal(schema.properties.params.additionalProperties, false);
  assert.ok(!('sql' in schema.properties.params.properties));
  assert.deepEqual(readPick('{"id":"churn","params":{"days":30}}', ENTRIES), { id: 'churn', params: { days: 30 }, errors: [] });
  assert.equal(readPick('{"id":"none","params":{}}', ENTRIES), null);
  assert.equal(readPick('{"id":"drop_everything","params":{}}', ENTRIES), null);
  assert.equal(readPick('not json', ENTRIES), null);
  assert.deepEqual(readPick('{"id":"mrr_now","params":{"query":"select * from auth.users"}}', ENTRIES)?.params, {});
  assert.equal(readPick('{"id":"mrr_now","params":{"env":"everything"}}', ENTRIES)?.errors.length, 1);
});

test('numbers: small ratios show counts, missing values say so, money and percent are formatted', () => {
  assert.equal(formatNumber({ key: 'w', label: 'Win rate', value: null, unit: '%', kind: 'actual', small: true, counts: { num: 1, den: 2, accounts: 2 } }), '1 of 2');
  assert.equal(formatNumber({ key: 'w', label: 'Win rate', value: null, unit: '%', kind: 'actual', small: true, counts: { num: 0, den: 0, accounts: 0 } }), '0 of 0');
  assert.equal(formatNumber({ key: 'w', label: 'Win rate', value: 40, unit: '%', kind: 'actual', small: false, counts: { num: 4, den: 10, accounts: 10 } }), '40%');
  assert.equal(formatNumber({ key: 'l', label: 'LTV', value: null, unit: 'USD', kind: 'estimate' }), 'Not enough data');
  assert.equal(formatNumber({ key: 'm', label: 'MRR', value: 12500, unit: 'USD', kind: 'actual' }), '$12,500');
  assert.equal(formatNumber({ key: 'm', label: 'MRR', value: 0, unit: 'USD', kind: 'actual' }), '$0');
  assert.equal(formatNumber({ key: 'r', label: 'Readiness', value: 82, unit: 'of 100', kind: 'actual' }), '82 / 100');
});

test('starter questions take one example per area', () => {
  const s = starterQuestions(ENTRIES);
  assert.equal(s.length, new Set(ENTRIES.map((e) => e.area)).size);
});

test('old admin links go to a page that exists here, or nowhere', () => {
  assert.equal(pageLink('/dashboard/platform#money/contracts'), '/dashboard/platform/money?tab=contracts');
  assert.equal(pageLink('/dashboard/platform#risk/audit'), '/dashboard/platform?tab=audit');
  for (const link of ['/dashboard/platform#growth/pipeline', '/dashboard/platform#build/engineering', 'https://example.com', 'javascript:alert(1)', '', null]) {
    assert.equal(pageLink(link), null, String(link));
  }
});
