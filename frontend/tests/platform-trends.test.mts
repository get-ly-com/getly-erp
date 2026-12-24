import test from 'node:test';
import assert from 'node:assert/strict';
import { type Market, change, freshness, goMarkets, headline, money, partText, pick, topReasons } from '@/lib/platformTrends';

const market = (over: Partial<Market> = {}, parts: Partial<Market['parts']> = {}): Market => ({
  country: 'ES', name: 'Spain', region: 'Europe', checked: true, score: 77, known: 100, signal: 'go', before: null, before_on: null, choice: null, note: null, choice_at: null, ...over,
  parts: {
    law: { points: 35, max: 35, mandate: 'planned', last: null, dates: [{ date: '2027-01-01', who: 'Companies' }] },
    growth: { points: 8.6, max: 20, value: 2.592, year: 2025, forecast: false }, firms: { points: 19.5, max: 20, value: 110000, year: 2024, before: 100000 },
    size: { points: 13.7, max: 15, value: 1.72e12, year: 2025 }, own: { points: 0, max: 10, value: 0 }, ...parts
  }
});

test('every fact is told with its date or year', () => {
  const m = market();
  assert.equal(partText(m, 'law'), 'Next step on 1 Jan 2027: Companies');
  assert.equal(partText(m, 'growth'), '2.6% in 2025');
  assert.equal(partText(market({}, { growth: { points: 14, max: 20, value: 4.1, year: 2027, forecast: true } }), 'growth'), '4.1% forecast for 2027');
  assert.equal(partText(m, 'firms'), '110,000 registered in 2024, up 10% on the year before');
  assert.equal(partText(m, 'size'), '$1.7 trillion in 2025');
  assert.equal(partText(m, 'own'), 'None in the last 90 days');
  assert.equal(partText(market({}, { own: { points: 4, max: 10, value: 1 } }), 'own'), '1 live company in the last 90 days');
});

test('new companies going down, level or with no year before', () => {
  const firms = (value: number, before: number | null) => partText(market({}, { firms: { points: 1, max: 20, value, year: 2024, before } }), 'firms');
  assert.match(firms(90, 100), /down 10% on/);
  assert.match(firms(100, 100), /same as the year before/);
  assert.equal(firms(100, null), '100 registered in 2024');
});

test('a missing figure is called missing, never zero', () => {
  const m = market({}, { growth: { points: null, max: 20, value: null, year: null, forecast: null }, firms: { points: null, max: 12, value: null, year: null, before: null }, size: { points: null, max: 15, value: null, year: null } });
  assert.deepEqual([partText(m, 'growth'), partText(m, 'firms'), partText(m, 'size')], ['No figure', 'No recent figure', 'No recent figure']);
});

test('the law line for each kind of country', () => {
  const law = (over: object, checked = true) => partText(market({ checked }, { law: { points: 8, max: 35, dates: [], ...over } }), 'law');
  assert.equal(law({ points: null }, false), 'Our country setup isn’t checked yet');
  assert.equal(law({ points: null }), 'Our country setup doesn’t say');
  assert.equal(law({ last: '2025-07-01' }), 'Already required since 1 Jul 2025');
  assert.equal(law({ mandate: 'none' }), 'No law planned');
  assert.equal(law({ mandate: 'planned' }), 'No date on file');
});

test('the main reasons are the strongest parts only', () => {
  assert.deepEqual(topReasons(market()), ['law', 'firms']);
  assert.deepEqual(topReasons(market({}, { law: { points: 0, max: 35, dates: [] }, firms: { points: null, max: 12, value: null, year: null, before: null }, size: { points: 0, max: 15, value: 1, year: 2025 } })), ['growth']);
});

test('change against a month ago', () => {
  assert.equal(change({ score: 77, before: 70, before_on: '2026-11-20' }), 'Up 7');
  assert.equal(change({ score: 60, before: 70, before_on: '2026-11-20' }), 'Down 10');
  assert.equal(change({ score: 70, before: 70, before_on: '2026-11-20' }), 'No change');
  assert.equal(change({ score: 70, before: null, before_on: null }), '—');
});

test('the headline names the strongest and skips markets decided against', () => {
  const four = ['Spain', 'Poland', 'Oman', 'Ireland'].map((name) => market({ name }));
  assert.equal(headline(four), '4 markets are ready to enter. The strongest are Spain, Poland and Oman.');
  assert.equal(headline(four.slice(0, 2)), '2 markets are ready to enter. They are Spain and Poland.');
  assert.equal(headline([four[0], market({ name: 'Oman', choice: 'no' })]), 'One market is ready to enter: Spain.');
  assert.equal(headline([market({ signal: 'watch' })]), 'No market has a strong enough signal right now.');
  assert.equal(headline([market({ choice: 'go' })]), 'You have decided on every market with a strong signal.');
  assert.equal(goMarkets(four).length, 4);
});

test('filters by signal, region and name', () => {
  const rows = [market(), market({ country: 'OM', name: 'Oman', region: 'Middle East' }), market({ country: 'GB', name: 'United Kingdom', signal: 'watch' })];
  const names = (f: Partial<Parameters<typeof pick>[1]>) => pick(rows, { signal: 'all', region: '', search: '', ...f }).map((m) => m.country);
  assert.deepEqual(names({}), ['ES', 'OM', 'GB']);
  assert.deepEqual(names({ signal: 'watch' }), ['GB']);
  assert.deepEqual(names({ region: 'Middle East' }), ['OM']);
  assert.deepEqual(names({ search: ' king ' }), ['GB']);
  assert.deepEqual(names({ search: 'om' }), ['OM', 'GB']);
});

test('money and freshness', () => {
  assert.deepEqual([money(3.05e13), money(5.4e10), money(2.5e8)], ['$30.5 trillion', '$54 billion', '$250 million']);
  const ok = { metric: 'gdp', ok_at: '2026-12-21T05:32:00Z', error: null, waiting: false };
  assert.deepEqual(freshness([ok]), { text: 'World Bank figures from 21 Dec 2026. New ones are fetched every Monday.', problem: '' });
  assert.match(freshness([ok, { ...ok, metric: 'firms', error: 'No answer' }]).problem, /new companies \(No answer\)/);
  assert.match(freshness([{ ...ok, ok_at: null, error: 'No answer' }]).problem, /Try again in a minute/);
  assert.deepEqual(freshness([]), { text: '', problem: '' });
});
