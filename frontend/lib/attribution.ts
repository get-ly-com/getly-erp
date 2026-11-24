// Performance attribution from the company's real trades (treasury.portfolio) and real daily prices
// (/api/finance/attribution-prices). Nothing here is look-through: holdings are rebuilt day by day
// from the trade log, so a share bought in June only counts from June.
//
// Daily book, per holding and day:
//   capital at work  c = value at the previous close + money put in by buys that day
//   gain             g = value at today's close - value at the previous close - buys + sells + dividends
// Buys count from the start of the day and sales at the end, so the day's return g / c is exact
// for the trade prices and fees actually paid. Dividends are counted on the ex-date and treated as
// paid out to the company. The portfolio's daily return is sum(g) / sum(c), and the time-weighted
// return (TWR) chains those daily returns, so buys and sales don't move it.
//
// Attribution is Brinson-Fachler by asset class, worked out each day and linked over the period
// with Carino's method, so allocation + selection + interaction equals the active return exactly
// (any residual is floating point and is shown). The benchmark is the company's target weights,
// rebalanced daily, each asset class priced by a proxy fund with dividends included.

import type { AssetClass, Trade } from '@/lib/portfolio';

export type PriceSeries = {
  symbol: string; name: string | null; price: number | null; time: string | null;
  closes: [string, number][];      // split adjusted, not dividend adjusted
  dividends: [string, number][];   // ex-date, amount per share
  splits: [string, number][];      // date, new shares per old share
};

export type Proxies = Record<AssetClass, string>;
export const ORDER: AssetClass[] = ['equity', 'bond', 'cash', 'alternative'];
export const DEFAULT_PROXIES: Proxies = { equity: 'VTI', bond: 'AGG', cash: 'BIL', alternative: 'GLD' };

type Cell = { c: number; g: number; v: number };
export type Day = { date: string; cells: Record<string, Cell>; C: number; G: number; V: number; r: number | null; ret: Record<string, number> };
// From the company's side: buys negative, sales and dividends positive
export type Flow = { date: string; amount: number; kind: 'trade' | 'dividend' | 'value' };
export type Holding = { symbol: string; asset_class: AssetClass; quantity: number; cost: number; realised: number; income: number; price: number; value: number; unrealised: number };

export type Book = { days: Day[]; flows: Flow[]; holdings: Holding[]; traded: string[]; unpriced: string[]; inception: string | null };

const finite = (x: number) => Number.isFinite(x);

// Rebuild the book from the trade log. `extra` are tickers needed only for their returns (proxies, benchmark).
export function rebuild(trades: Trade[], classOf: Record<string, AssetClass>, prices: Record<string, PriceSeries>, extra: string[] = []): Book {
  const sorted = [...trades].sort((a, b) => a.trade_date.localeCompare(b.trade_date) || (a.side === b.side ? 0 : a.side === 'buy' ? -1 : 1));
  const symbols = Array.from(new Set(sorted.map((t) => t.symbol)));
  const traded = symbols.filter((s) => prices[s]?.closes.length);
  const unpriced = symbols.filter((s) => !prices[s]?.closes.length);
  const useTrades = sorted.filter((t) => traded.includes(t.symbol));
  if (!useTrades.length) return { days: [], flows: [], holdings: [], traded, unpriced, inception: null };

  const inception = useTrades[0].trade_date;
  const all = Array.from(new Set([...traded, ...extra.filter((s) => prices[s]?.closes.length)]));
  // Trading days: every date any of the series has a close, from the last one before the first trade
  const dates = Array.from(new Set(all.flatMap((s) => prices[s].closes.map(([d]) => d)))).sort();
  const before = dates.filter((d) => d < inception);
  const calendar = dates.filter((d) => d >= (before.length ? before[before.length - 1] : inception));
  const n = calendar.length;
  const indexOn = (date: string) => {
    const i = calendar.findIndex((d) => d >= date);
    return i === -1 ? n - 1 : i;
  };

  // Close on each calendar day, carried forward over gaps; dividends on the first trading day on or after the ex-date
  const close: Record<string, number[]> = {};
  const divs: Record<string, number[]> = {};
  for (const s of all) {
    const map = new Map(prices[s].closes);
    let last = NaN;
    close[s] = calendar.map((d) => (last = map.get(d) ?? last));
    divs[s] = new Array(n).fill(0);
    for (const [d, amount] of prices[s].dividends) if (d > calendar[0] && d <= calendar[n - 1]) divs[s][indexOn(d)] += amount;
  }
  // Shares bought before a split are counted in today's shares
  const splitFactor = (s: string, date: string) => (prices[s]?.splits || []).filter(([d]) => d > date).reduce((f, [, r]) => f * r, 1);

  const byDay = new Map<string, Trade[]>();
  for (const t of useTrades) {
    const key = `${t.symbol}|${indexOn(t.trade_date)}`;
    byDay.set(key, [...(byDay.get(key) || []), t]);
  }

  const q: Record<string, number> = {}, cost: Record<string, number> = {}, realised: Record<string, number> = {}, income: Record<string, number> = {}, lastPrice: Record<string, number> = {};
  const flows: Flow[] = [];
  const days: Day[] = [];

  for (let t = 0; t < n; t += 1) {
    const cells: Record<string, Cell> = {};
    let C = 0, G = 0, V = 0;
    for (const s of traded) {
      const qPrev = q[s] || 0;
      const pPrev = t > 0 ? close[s][t - 1] : NaN;
      let buys = 0, sales = 0;
      for (const tr of byDay.get(`${s}|${t}`) || []) {
        const shares = Number(tr.quantity) * splitFactor(s, tr.trade_date);
        const amount = Number(tr.quantity) * Number(tr.price);
        const fees = Number(tr.fees) || 0;
        lastPrice[s] = Number(tr.price) / splitFactor(s, tr.trade_date);
        if (tr.side === 'buy') {
          buys += amount + fees;
          q[s] = (q[s] || 0) + shares;
          cost[s] = (cost[s] || 0) + amount + fees;
          flows.push({ date: tr.trade_date, amount: -(amount + fees), kind: 'trade' });
        } else {
          const proceeds = amount - fees;
          const held = q[s] || 0;
          const share = held > 0 ? Math.min(shares / held, 1) : 0;
          sales += proceeds;
          realised[s] = (realised[s] || 0) + proceeds - (cost[s] || 0) * share;
          cost[s] = (cost[s] || 0) * (1 - share);
          q[s] = Math.max(held - shares, 0);
          flows.push({ date: tr.trade_date, amount: proceeds, kind: 'trade' });
        }
      }
      const dividend = qPrev * divs[s][t];
      if (dividend > 0) {
        income[s] = (income[s] || 0) + dividend;
        flows.push({ date: calendar[t], amount: dividend, kind: 'dividend' });
      }
      if (finite(close[s][t])) lastPrice[s] = close[s][t];
      const p = lastPrice[s] ?? NaN;
      const prev = finite(pPrev) ? pPrev : p;
      const vPrev = qPrev > 0 ? qPrev * prev : 0;
      const v = (q[s] || 0) > 0 ? (q[s] || 0) * p : 0;
      const c = vPrev + buys;
      const g = v - vPrev - buys + sales + dividend;
      if (c > 0 || v > 0 || g !== 0) cells[s] = { c, g, v };
      C += c; G += g; V += v;
    }
    const ret: Record<string, number> = {};
    for (const s of all) {
      const p0 = t > 0 ? close[s][t - 1] : NaN, p1 = close[s][t];
      if (finite(p0) && finite(p1) && p0 > 0) ret[s] = (p1 + divs[s][t]) / p0 - 1;
    }
    days.push({ date: calendar[t], cells, C, G, V, r: C > 1e-9 ? G / C : null, ret });
  }

  const holdings: Holding[] = traded.map((s) => {
    const price = lastPrice[s] ?? 0;
    const value = (q[s] || 0) * price;
    return {
      symbol: s, asset_class: classOf[s] || 'equity', quantity: q[s] || 0, cost: cost[s] || 0,
      realised: realised[s] || 0, income: income[s] || 0, price, value, unrealised: value - (cost[s] || 0)
    };
  });
  return { days, flows, holdings, traded, unpriced, inception };
}

// ---------- Linking and money-weighted return ----------

// Carino's factor: ln(1+r) - ln(1+b) over r - b, or 1/(1+r) when they are equal
export const carino = (r: number, b: number) => (Math.abs(r - b) < 1e-12 ? 1 / (1 + r) : (Math.log(1 + r) - Math.log(1 + b)) / (r - b));

const YEAR = 365 * 86400000;
const time = (d: string) => new Date(`${d}T00:00:00Z`).getTime();

// Annual internal rate of return on dated cash flows (XIRR). Null when it has no answer.
export function xirr(flows: Flow[]): number | null {
  const fs = flows.filter((f) => Math.abs(f.amount) > 1e-9);
  if (!fs.some((f) => f.amount > 0) || !fs.some((f) => f.amount < 0)) return null;
  const t0 = Math.min(...fs.map((f) => time(f.date)));
  const yrs = fs.map((f) => (time(f.date) - t0) / YEAR);
  const npv = (r: number) => fs.reduce((sum, f, i) => sum + f.amount / (1 + r) ** yrs[i], 0);
  // Bisection on a wide bracket; NPV falls as the rate rises for a normal invest-then-receive pattern
  let lo = -0.9999, hi = 1e4;
  let flo = npv(lo), fhi = npv(hi);
  if (!finite(flo) || !finite(fhi) || flo * fhi > 0) return null;
  for (let i = 0; i < 300; i += 1) {
    const mid = (lo + hi) / 2;
    const fm = npv(mid);
    if (Math.abs(fm) < 1e-10 || hi - lo < 1e-12) return mid;
    if (fm * flo > 0) { lo = mid; flo = fm; } else { hi = mid; fhi = fm; }
  }
  return (lo + hi) / 2;
}

// ---------- Periods ----------

export type PeriodId = '1M' | '3M' | 'YTD' | 'ALL';
export const PERIODS: { id: PeriodId; label: string }[] = [
  { id: '1M', label: '1 month' }, { id: '3M', label: '3 months' }, { id: 'YTD', label: 'Year to date' }, { id: 'ALL', label: 'Since first trade' }
];

// Returns are counted for trading days after this date
export function periodStart(id: PeriodId, asOf: string): string {
  const d = new Date(`${asOf}T00:00:00Z`);
  if (id === 'YTD') return `${d.getUTCFullYear() - 1}-12-31`;
  if (id === 'ALL') return '0000-01-01';
  d.setUTCMonth(d.getUTCMonth() - (id === '1M' ? 1 : 3));
  return d.toISOString().slice(0, 10);
}

// ---------- Analysis for one period ----------

export type ClassRow = {
  asset_class: AssetClass; proxy: string; weight: number; target: number; ret: number | null; benchRet: number;
  allocation: number; selection: number; interaction: number; total: number;
};
export type HoldingRow = Holding & { weight: number; ret: number | null; contribution: number; gain: number };
export type Point = { date: string; port: number; bench: number | null; spy: number | null };

export type Analysis = {
  from: string; to: string; days: number;
  twr: number; mwr: number | null; mwrAnnual: number | null; annualised: number | null;
  bench: number | null; spy: number | null; active: number | null;
  classes: ClassRow[] | null; effects: { allocation: number; selection: number; interaction: number; residual: number } | null;
  missingProxies: string[];
  holdings: HoldingRow[]; contributionResidual: number;
  gain: number; startValue: number; endValue: number; netInvested: number; income: number;
  line: Point[];
};

export function analyse(book: Book, start: string, targets: Partial<Record<AssetClass, number>>, proxies: Proxies, benchmark: string): Analysis | null {
  const window = book.days.map((d, i) => ({ d, i })).filter(({ d }) => d.date > start && d.r !== null);
  if (!window.length) return null;
  const first = window[0].i;
  const startValue = first > 0 ? book.days[first - 1].V : 0;
  const end = book.days[window[window.length - 1].i];
  const classOf = Object.fromEntries(book.holdings.map((h) => [h.symbol, h.asset_class])) as Record<string, AssetClass>;

  // Target weights as fractions, scaled to add up to one
  const tTotal = ORDER.reduce((sum, c) => sum + Number(targets[c] || 0), 0);
  const W = Object.fromEntries(ORDER.map((c) => [c, tTotal > 0 ? Number(targets[c] || 0) / tTotal : 0])) as Record<AssetClass, number>;
  const heldClasses = new Set(window.flatMap(({ d }) => Object.keys(d.cells).filter((s) => d.cells[s].c > 0).map((s) => classOf[s])));
  const used = ORDER.filter((c) => W[c] > 0 || heldClasses.has(c));
  const missingProxies = tTotal > 0 ? used.filter((c) => !window.every(({ d }) => finite(d.ret[proxies[c]]))).map((c) => proxies[c]) : [];
  const canAttribute = tTotal > 0 && missingProxies.length === 0;
  const hasSpy = window.every(({ d }) => finite(d.ret[benchmark]));

  let growth = 1, benchGrowth = 1, spyGrowth = 1;
  const linked = Object.fromEntries(used.map((c) => [c, { allocation: 0, selection: 0, interaction: 0 }])) as Record<AssetClass, { allocation: number; selection: number; interaction: number }>;
  const weightSum: Record<string, number> = {};
  const classGrowth: Record<string, number> = {}, classHeld: Record<string, boolean> = {}, proxyGrowth: Record<string, number> = {};
  const contrib: Record<string, number> = {}, holdGrowth: Record<string, number> = {}, holdGain: Record<string, number> = {}, holdWeight: Record<string, number> = {};
  const daily: { r: number; b: number; e: Record<string, { allocation: number; selection: number; interaction: number }>; contrib: Record<string, number> }[] = [];
  const line: Point[] = [];

  for (const { d } of window) {
    const r = d.r!;
    const contribDay: Record<string, number> = {};
    for (const [s, cell] of Object.entries(d.cells)) {
      contribDay[s] = cell.g / d.C;
      holdGain[s] = (holdGain[s] || 0) + cell.g;
      holdWeight[s] = (holdWeight[s] || 0) + cell.c / d.C;
      if (cell.c > 0) holdGrowth[s] = (holdGrowth[s] ?? 1) * (1 + cell.g / cell.c);
    }
    let b = NaN;
    const e: Record<string, { allocation: number; selection: number; interaction: number }> = {};
    if (canAttribute) {
      b = used.reduce((sum, c) => sum + W[c] * d.ret[proxies[c]], 0);
      for (const c of used) {
        let Cc = 0, Gc = 0;
        for (const [s, cell] of Object.entries(d.cells)) if (classOf[s] === c) { Cc += cell.c; Gc += cell.g; }
        const w = Cc / d.C;
        const bc = d.ret[proxies[c]];
        const Rc = Cc > 0 ? Gc / Cc : bc;  // not held that day: no selection effect
        e[c] = { allocation: (w - W[c]) * (bc - b), selection: W[c] * (Rc - bc), interaction: (w - W[c]) * (Rc - bc) };
        weightSum[c] = (weightSum[c] || 0) + w;
        if (Cc > 0) { classGrowth[c] = (classGrowth[c] ?? 1) * (1 + Rc); classHeld[c] = true; }
        proxyGrowth[c] = (proxyGrowth[c] ?? 1) * (1 + bc);
      }
      benchGrowth *= 1 + b;
    }
    growth *= 1 + r;
    if (hasSpy) spyGrowth *= 1 + d.ret[benchmark];
    daily.push({ r, b, e, contrib: contribDay });
    line.push({ date: d.date, port: (growth - 1) * 100, bench: canAttribute ? (benchGrowth - 1) * 100 : null, spy: hasSpy ? (spyGrowth - 1) * 100 : null });
  }

  const R = growth - 1;
  const B = canAttribute ? benchGrowth - 1 : null;
  let classes: ClassRow[] | null = null;
  let effects: Analysis['effects'] = null;
  if (B !== null) {
    const K = carino(R, B);
    for (const day of daily) {
      const k = carino(day.r, day.b) / K;
      for (const c of used) {
        linked[c].allocation += day.e[c].allocation * k;
        linked[c].selection += day.e[c].selection * k;
        linked[c].interaction += day.e[c].interaction * k;
      }
    }
    classes = used.map((c) => ({
      asset_class: c, proxy: proxies[c], weight: (weightSum[c] || 0) / daily.length, target: W[c],
      ret: classHeld[c] ? classGrowth[c] - 1 : null, benchRet: (proxyGrowth[c] ?? 1) - 1,
      ...linked[c], total: linked[c].allocation + linked[c].selection + linked[c].interaction
    }));
    const sum = (key: 'allocation' | 'selection' | 'interaction') => classes!.reduce((s, x) => s + x[key], 0);
    effects = { allocation: sum('allocation'), selection: sum('selection'), interaction: sum('interaction'), residual: 0 };
    effects.residual = (R - B) - (effects.allocation + effects.selection + effects.interaction);
  }

  // Contribution to the portfolio's return, linked with Carino against zero so they add up to the TWR
  const Kc = carino(R, 0);
  for (const day of daily) {
    const k = carino(day.r, 0) / Kc;
    for (const [s, x] of Object.entries(day.contrib)) contrib[s] = (contrib[s] || 0) + x * k;
  }
  const holdings: HoldingRow[] = book.holdings
    .filter((h) => holdGain[h.symbol] !== undefined)
    .map((h) => ({ ...h, weight: (holdWeight[h.symbol] || 0) / daily.length, ret: holdGrowth[h.symbol] !== undefined ? holdGrowth[h.symbol] - 1 : null, contribution: contrib[h.symbol] || 0, gain: holdGain[h.symbol] || 0 }))
    .sort((a, b) => b.contribution - a.contribution);
  const contributionResidual = R - holdings.reduce((s, h) => s + h.contribution, 0);

  // Money-weighted: what was there at the start, every buy, sale and dividend in the period, and the value at the end
  const from = book.days[first - 1]?.date ?? book.days[first].date;
  const inPeriod = book.flows.filter((f) => f.date > (first > 0 ? from : '0000') && f.date <= end.date);
  const cash: Flow[] = [...(startValue > 0 ? [{ date: from, amount: -startValue, kind: 'value' as const }] : []), ...inPeriod, { date: end.date, amount: end.V, kind: 'value' }];
  const irr = xirr(cash);
  const t0 = Math.min(...cash.map((f) => time(f.date)));
  const span = (time(end.date) - t0) / YEAR;
  const spanAll = (time(end.date) - time(from)) / YEAR;

  return {
    from, to: end.date, days: daily.length,
    twr: R, annualised: spanAll >= 1 ? (1 + R) ** (1 / spanAll) - 1 : null,
    mwr: irr === null ? null : (1 + irr) ** span - 1, mwrAnnual: irr,
    bench: B, spy: hasSpy ? spyGrowth - 1 : null, active: B === null ? null : R - B,
    classes, effects, missingProxies,
    holdings, contributionResidual,
    gain: window.reduce((s, { d }) => s + d.G, 0), startValue, endValue: end.V,
    netInvested: -inPeriod.filter((f) => f.kind === 'trade').reduce((s, f) => s + f.amount, 0),
    income: inPeriod.filter((f) => f.kind === 'dividend').reduce((s, f) => s + f.amount, 0),
    line
  };
}

// Last point of each month (or week, for short periods), for the bar chart
export function buckets(line: Point[]): { label: string; point: Point }[] {
  const month = (d: string) => d.slice(0, 7);
  const months = new Set(line.map((p) => month(p.date)));
  const key = months.size >= 3 ? month : (d: string) => {
    const t = new Date(`${d}T00:00:00Z`);
    t.setUTCDate(t.getUTCDate() - ((t.getUTCDay() + 6) % 7));
    return t.toISOString().slice(0, 10);
  };
  const out: { label: string; point: Point }[] = [];
  line.forEach((p, i) => {
    if (i === line.length - 1 || key(line[i + 1].date) !== key(p.date)) {
      const label = months.size >= 3
        ? new Date(`${p.date.slice(0, 7)}-01T00:00:00Z`).toLocaleDateString('en-US', { month: 'short', timeZone: 'UTC' })
        : new Date(`${p.date}T00:00:00Z`).toLocaleDateString('en-US', { month: 'short', day: 'numeric', timeZone: 'UTC' });
      out.push({ label, point: p });
    }
  });
  return out;
}
