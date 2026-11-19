// Numeric sanity checks for lib/attribution.ts. Run with: node scripts/attribution-checks.mjs
// (Node 22.6+ strips the TypeScript types itself.) Exits non-zero if any check fails.
import { analyse, carino, rebuild, xirr } from '../lib/attribution.ts';

let failed = 0;
const near = (name, got, want, tol = 1e-10) => {
  const ok = Number.isFinite(got) && Math.abs(got - want) <= tol;
  if (!ok) failed += 1;
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}: ${got} (want ${want})`);
};

// Seeded random numbers so the checks are repeatable
let seed = 7;
const rand = () => ((seed = (seed * 16807) % 2147483647) / 2147483647);

// Daily dates from 2026-01-01
const dates = Array.from({ length: 160 }, (_, i) => new Date(Date.UTC(2026, 0, 1 + i)).toISOString().slice(0, 10));
const walk = (start, drift, vol) => {
  let p = start;
  return dates.map((d, i) => [d, i === 0 ? p : (p *= 1 + drift + (rand() - 0.5) * vol)]);
};
const series = (symbol, closes, dividends = []) => ({ symbol, name: symbol, price: closes[closes.length - 1][1], time: null, closes, dividends, splits: [] });
const trade = (symbol, side, quantity, price, trade_date, fees = 0) => ({ id: `${symbol}${trade_date}${side}`, symbol, side, quantity, price, fees, trade_date, note: null });
const proxies = { equity: 'EQ', bond: 'BD', cash: 'CS', alternative: 'AL' };

const prices = {
  EQ: series('EQ', walk(100, 0.0006, 0.03), [['2026-03-15', 0.4]]),
  BD: series('BD', walk(50, 0.0001, 0.006), [['2026-02-01', 0.15], ['2026-03-01', 0.15], ['2026-04-01', 0.15]]),
  CS: series('CS', walk(100, 0.00012, 0.0002)),
  AL: series('AL', walk(200, 0.001, 0.02)),
  STOCK1: series('STOCK1', walk(80, 0.001, 0.05)),
  STOCK2: series('STOCK2', walk(30, -0.0004, 0.04), [['2026-04-10', 0.2]]),
  SPY: series('SPY', walk(500, 0.0005, 0.025))
};
const close = (s, d) => prices[s].closes.find(([x]) => x === d)[1];
const prevClose = (s, d) => prices[s].closes[prices[s].closes.findIndex(([x]) => x === d) - 1][1];

// 1. A messy real-looking book: effects add up to the active return, contributions add up to the TWR
{
  const classOf = { STOCK1: 'equity', STOCK2: 'equity', EQ: 'equity', BD: 'bond', CS: 'cash', AL: 'alternative' };
  const trades = [
    trade('EQ', 'buy', 50, 101, '2026-01-05', 1), trade('BD', 'buy', 100, 50.2, '2026-01-05', 1),
    trade('STOCK1', 'buy', 30, 81, '2026-02-02', 1), trade('CS', 'buy', 40, 100.1, '2026-03-02', 1),
    trade('AL', 'buy', 5, 210, '2026-04-01', 1), trade('STOCK2', 'buy', 100, 29, '2026-04-20', 1),
    trade('STOCK1', 'sell', 12, 95, '2026-05-01', 1), trade('EQ', 'buy', 10, 110, '2026-05-15', 1)
  ];
  const book = rebuild(trades, classOf, prices, ['EQ', 'BD', 'CS', 'AL', 'SPY']);
  const targets = { equity: 50, bond: 25, cash: 20, alternative: 5 };
  for (const start of ['0000-01-01', '2026-03-31', '2026-05-01']) {
    const a = analyse(book, start, targets, proxies, 'SPY');
    const sum = a.effects.allocation + a.effects.selection + a.effects.interaction;
    near(`effects add up to active return (after ${start})`, sum, a.active, 1e-12);
    near(`class totals add up to active return (after ${start})`, a.classes.reduce((s, c) => s + c.total, 0), a.active, 1e-12);
    near(`contributions add up to TWR (after ${start})`, a.holdings.reduce((s, h) => s + h.contribution, 0), a.twr, 1e-12);
  }
  // Money: gains in the period equal end value - start value - net money in + dividends
  const a = analyse(book, '0000-01-01', targets, proxies, 'SPY');
  near('gain reconciles to values and flows', a.gain, a.endValue - a.startValue - a.netInvested + a.income, 1e-6);
  // Realised + unrealised + income equals total gain since the first trade
  const h = book.holdings.reduce((s, x) => s + x.realised + x.unrealised + x.income, 0);
  near('realised + unrealised + income = total gain', h, a.gain, 1e-6);
}

// 2. A portfolio that is the benchmark has zero effects: one class, bought at the previous close, no fees
{
  const d = '2026-01-10';
  const book = rebuild([trade('EQ', 'buy', 10, prevClose('EQ', d), d)], { EQ: 'equity' }, prices, ['EQ', 'SPY']);
  const a = analyse(book, '0000-01-01', { equity: 100 }, proxies, 'SPY');
  near('benchmark copy: active return', a.active, 0, 1e-12);
  near('benchmark copy: allocation', a.effects.allocation, 0, 1e-12);
  near('benchmark copy: selection', a.effects.selection, 0, 1e-12);
  near('benchmark copy: interaction', a.effects.interaction, 0, 1e-12);
}

// 3. Same with four classes held exactly at target weights every day (book built by hand)
{
  const W = { equity: 0.5, bond: 0.25, cash: 0.2, alternative: 0.05 };
  const sym = { equity: 'EQ', bond: 'BD', cash: 'CS', alternative: 'AL' };
  const days = dates.slice(1).map((date) => {
    const ret = {}; const cells = {}; let G = 0;
    for (const c of Object.keys(W)) {
      const s = sym[c];
      const i = prices[s].closes.findIndex(([x]) => x === date);
      ret[s] = prices[s].closes[i][1] / prices[s].closes[i - 1][1] - 1;
      cells[s] = { c: W[c] * 1000, g: W[c] * 1000 * ret[s], v: 0 };
      G += cells[s].g;
    }
    ret.SPY = 0.001;
    return { date, cells, C: 1000, G, V: 1000, r: G / 1000, ret };
  });
  const holdings = Object.entries(sym).map(([c, s]) => ({ symbol: s, asset_class: c, quantity: 0, cost: 0, realised: 0, income: 0, price: 0, value: 0, unrealised: 0 }));
  const a = analyse({ days, flows: [], holdings, traded: Object.values(sym), unpriced: [], inception: dates[1] }, '0000-01-01', { equity: 50, bond: 25, cash: 20, alternative: 5 }, proxies, 'SPY');
  near('at target weights: active return', a.active, 0, 1e-12);
  for (const c of a.classes) near(`at target weights: ${c.asset_class} effect`, Math.abs(c.allocation) + Math.abs(c.selection) + Math.abs(c.interaction), 0, 1e-12);
}

// 4. One-day Brinson-Fachler by hand: weights 60/40 vs 50/50, returns 2%/1% vs 1.5%/0.5%
{
  const w = [0.6, 0.4], W = [0.5, 0.5], R = [0.02, 0.01], b = [0.015, 0.005];
  const B = W[0] * b[0] + W[1] * b[1];
  const r = w[0] * R[0] + w[1] * R[1];
  let total = 0;
  for (let i = 0; i < 2; i += 1) total += (w[i] - W[i]) * (b[i] - B) + W[i] * (R[i] - b[i]) + (w[i] - W[i]) * (R[i] - b[i]);
  near('one-day effects = r - B', total, r - B, 1e-15);
  near('Carino factor when r = b', carino(0.05, 0.05), 1 / 1.05, 1e-15);
}

// 5. TWR ignores when money is added; money-weighted return does not
{
  const d1 = '2026-01-10', d2 = '2026-03-10';
  const one = rebuild([trade('EQ', 'buy', 10, prevClose('EQ', d1), d1)], { EQ: 'equity' }, prices, ['EQ']);
  const two = rebuild([trade('EQ', 'buy', 10, prevClose('EQ', d1), d1), trade('EQ', 'buy', 90, prevClose('EQ', d2), d2)], { EQ: 'equity' }, prices, ['EQ']);
  const a1 = analyse(one, '0000-01-01', { equity: 100 }, proxies, 'EQ');
  const a2 = analyse(two, '0000-01-01', { equity: 100 }, proxies, 'EQ');
  near('TWR the same with a large later buy', a2.twr, a1.twr, 1e-12);
  // Expected: the fund's own daily total return chained from the day before the first buy
  const c = prices.EQ.closes, div = new Map(prices.EQ.dividends);
  let g = 1;
  for (let i = c.findIndex(([x]) => x === d1); i < c.length; i += 1) g *= (c[i][1] + (div.get(c[i][0]) || 0)) / c[i - 1][1];
  near('TWR of one holding = its chained total return', a1.twr, g - 1, 1e-12);
  // With one buy and no dividends paid out, money-weighted and time-weighted agree
  const cs = rebuild([trade('CS', 'buy', 10, prevClose('CS', d1), d1)], { CS: 'cash' }, prices, ['CS']);
  const a3 = analyse(cs, '0000-01-01', { cash: 100 }, proxies, 'CS');
  near('MWR = TWR with one buy and no dividends', a3.mwr, a3.twr, 1e-9);
  near('MWR differs once a dividend is paid out mid-way', Math.abs(a1.mwr - a1.twr) > 1e-5 ? 1 : 0, 1, 0);
}

// 6. XIRR: 100 in, 110 back a year later is 10%; 100 in, 50 after six months, 60 after a year
{
  near('XIRR one year 10%', xirr([{ date: '2025-01-01', amount: -100, kind: 'trade' }, { date: '2026-01-01', amount: 110, kind: 'value' }]), 0.1, 1e-9);
  const r = xirr([{ date: '2025-01-01', amount: -100, kind: 'trade' }, { date: '2025-07-02', amount: 50, kind: 'trade' }, { date: '2026-01-01', amount: 60, kind: 'value' }]);
  const npv = -100 + 50 / (1 + r) ** (182 / 365) + 60 / (1 + r) ** 1;
  near('XIRR solves NPV = 0', npv, 0, 1e-8);
}

console.log(failed ? `\n${failed} check(s) failed` : '\nAll checks passed');
process.exit(failed ? 1 : 0);
