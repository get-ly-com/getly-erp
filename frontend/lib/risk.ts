// Risk, worked out from the company's real exposures: investments (treasury.portfolio at live
// prices, through analyse() in lib/portfolio.ts), cash and borrowing (treasury.overview), and the
// limits and handled alerts it keeps in treasury.risk_overview.
// Return-based figures are "look-through": today's holdings over the price history we have (up to
// two years of daily prices). Stress tests apply stated shocks to today's holdings.

import { normPdf } from './finance';
import { AssetClass, CLASS_LABEL, PortfolioData, Quote, analyse } from './portfolio';
import { Overview, exposures } from './treasury';

export type LimitKey = 'var' | 'holding' | 'class' | 'cash_months' | 'floating';
export type Limits = {
  max_var_pct: number | null; max_holding_pct: number | null; max_class_pct: number | null;
  min_cash_months: number | null; max_floating_pct: number | null; updated_at: string; updated_by: string | null;
};
export type Ack = { id: string; alert_key: LimitKey; severity: 'near' | 'breach'; utilisation: number; note: string | null; acked_at: string; acked_by: string | null };
export type RiskData = { limits: Limits | null; spend: { monthly_out: number; months: number }; acks: Ack[] };

type Analysis = ReturnType<typeof analyse>;

// Assumed sensitivity to interest rates, in years: a 1% rise in rates takes about this many % off the price
export const BOND_DURATION = 6;
export const CASH_DURATION = 0.1;
// An alert opens at 80% of a limit; a handled alert stays hidden for 30 days unless it gets worse
export const NEAR = 80;
const ACK_DAYS = 30;
const WORSE_BY = 5;

const Z = { 95: 1.6449, 99: 2.3263 } as const;
const mean = (xs: number[]) => xs.reduce((a, b) => a + b, 0) / (xs.length || 1);
const std = (xs: number[]) => {
  const m = mean(xs);
  return Math.sqrt(xs.reduce((a, b) => a + (b - m) ** 2, 0) / Math.max(1, xs.length - 1));
};
const compound = (rs: number[]) => rs.reduce((g, r) => g * (1 + r), 1) - 1;

// The look-through daily return series behind analyse(), read back from its growth line
export function dailyReturns(a: Analysis) {
  return a.growthLine.map((p, i) => ({ date: p.date, r: p.port / (i ? a.growthLine[i - 1].port : 100) - 1 }));
}

// Loss at a confidence level, as a positive fraction, and the average loss beyond it
function tail(rs: number[], confidence: 95 | 99) {
  if (!rs.length) return { var: 0, cvar: 0 };
  const sorted = [...rs].sort((a, b) => a - b);
  const cut = Math.max(1, Math.floor(sorted.length * (1 - confidence / 100)));
  return { var: -sorted[cut - 1], cvar: -mean(sorted.slice(0, cut)) };
}

const windows = (rs: number[], days: number) => {
  const out: number[] = [];
  for (let i = days; i <= rs.length; i += 1) out.push(compound(rs.slice(i - days, i)));
  return out;
};

export type VarRow = { horizon: 1 | 10; confidence: 95 | 99; hist: number; histCvar: number; normal: number; normalCvar: number };

export function valueAtRisk(rs: number[], total: number) {
  const sd = std(rs);
  const ten = windows(rs, 10);
  const rows: VarRow[] = [];
  for (const horizon of [1, 10] as const) {
    for (const confidence of [95, 99] as const) {
      const h = tail(horizon === 1 ? rs : ten, confidence);
      const scale = sd * Math.sqrt(horizon);
      rows.push({
        horizon, confidence,
        hist: h.var * total, histCvar: h.cvar * total,
        normal: Z[confidence] * scale * total,
        normalCvar: (scale * normPdf(Z[confidence]) / (1 - confidence / 100)) * total
      });
    }
  }
  const worst = rs.length ? Math.min(...rs) : 0;
  return { rows, sd, days: rs.length, tenDayWindows: ten.length, worstDay: worst * total };
}

// Daily gains and losses in money, in equal-width buckets
export function histogram(rs: number[], total: number, buckets = 30) {
  if (rs.length < 2) return [];
  const pnl = rs.map((r) => r * total);
  const lo = Math.min(...pnl), hi = Math.max(...pnl);
  const width = (hi - lo) / buckets || 1;
  const bins = Array.from({ length: buckets }, (_, i) => ({ from: lo + i * width, to: lo + (i + 1) * width, count: 0 }));
  pnl.forEach((v) => { bins[Math.min(buckets - 1, Math.floor((v - lo) / width))].count += 1; });
  return bins;
}

// ---------- Stress tests ----------

export type Shock = { equity: number; rateBp: number; alt: number; fx: number };
export type Scenario = { id: string; name: string; line: string; shock: Shock };

export const SCENARIOS: Scenario[] = [
  { id: 'eq20', name: 'Shares fall 20%', line: 'Each share and stock fund moves by 20% times its beta', shock: { equity: -20, rateBp: 0, alt: 0, fx: 0 } },
  { id: 'eq35', name: 'Severe crash, shares fall 35%', line: 'Close to the falls in 2008 and early 2020', shock: { equity: -35, rateBp: 0, alt: 0, fx: 0 } },
  { id: 'r200', name: 'Interest rates up 2%', line: `Bond funds lose about ${BOND_DURATION * 2}%, floating-rate loans cost more`, shock: { equity: 0, rateBp: 200, alt: 0, fx: 0 } },
  { id: 'r100d', name: 'Interest rates down 1%', line: 'Bond funds gain, floating-rate loans cost less', shock: { equity: 0, rateBp: -100, alt: 0, fx: 0 } },
  { id: 'g15u', name: 'Gold and alternatives up 15%', line: 'Alternatives only', shock: { equity: 0, rateBp: 0, alt: 15, fx: 0 } },
  { id: 'g15d', name: 'Gold and alternatives down 15%', line: 'Alternatives only', shock: { equity: 0, rateBp: 0, alt: -15, fx: 0 } },
  { id: 'fx10', name: 'Your currency up 10%', line: 'Money owed to and by you in other currencies is worth less', shock: { equity: 0, rateBp: 0, alt: 0, fx: 10 } },
  { id: 'stag', name: 'Stagflation', line: 'Shares down 15%, rates up 1%, gold up 10%', shock: { equity: -15, rateBp: 100, alt: 10, fx: 0 } }
];

export type Exposures = {
  base: string; investments: number; cash: number; debt: number; floating: number;
  // Unhedged money owed to (+) or by (-) the company in other currencies, in the base currency.
  // null when today's rates aren't available and there is something to value.
  foreign: number | null; foreignCurrencies: string[];
};

export function exposuresOf(a: Analysis, o: Overview, rates: Record<string, number> | null): Exposures {
  const fx = exposures(o, rates);
  const priced = fx.every((e) => e.spot !== null || e.unhedged === 0);
  return {
    base: o.base,
    investments: a.total,
    cash: o.cash.reduce((sum, c) => sum + Number(c.balance), 0),
    debt: o.facilities.reduce((sum, f) => sum + Number(f.drawn), 0),
    floating: o.facilities.filter((f) => f.rate_type === 'floating').reduce((sum, f) => sum + Number(f.drawn), 0),
    foreign: priced ? fx.reduce((sum, e) => sum + e.unhedged * (e.spot || 0), 0) : null,
    foreignCurrencies: fx.filter((e) => e.unhedged !== 0).map((e) => e.currency)
  };
}

const betaOf = (beta: number | null) => (beta === null || !Number.isFinite(beta) ? 1 : Math.max(0, Math.min(2.5, beta)));

export function applyShock(a: Analysis, ex: Exposures, shock: Shock) {
  const dy = shock.rateBp / 10000;
  const holdings = a.rows.map((h) => {
    const move = h.asset_class === 'equity' ? (shock.equity / 100) * betaOf(h.beta)
      : h.asset_class === 'bond' ? -BOND_DURATION * dy
        : h.asset_class === 'cash' ? -CASH_DURATION * dy
          : shock.alt / 100;
    return { symbol: h.symbol, asset_class: h.asset_class, value: h.value, move: move * 100, change: h.value * move };
  });
  const byClass = (['equity', 'bond', 'cash', 'alternative'] as AssetClass[])
    .map((c) => ({ asset_class: c, change: holdings.filter((h) => h.asset_class === c).reduce((sum, h) => sum + h.change, 0) }))
    .filter((c) => holdings.some((h) => h.asset_class === c.asset_class));
  const investments = holdings.reduce((sum, h) => sum + h.change, 0);
  // Your currency up x%: one unit of foreign money buys 1 / (1 + x) as much of it
  const currency = ex.foreign === null ? 0 : ex.foreign * (1 / (1 + shock.fx / 100) - 1);
  return {
    holdings, byClass, investments, currency,
    total: investments + currency,
    extraInterest: ex.floating * dy,
    pct: ex.investments ? (investments / ex.investments) * 100 : 0
  };
}

// Today's holdings through the worst stretches in the price history: each holding moves exactly as
// its own price did between the two dates.
export type Replay = { id: string; name: string; from: string; to: string; change: number; byClass: { asset_class: AssetClass; change: number }[] };

const priceOn = (history: [string, number][], date: string) => {
  let found: number | null = null;
  for (const [d, p] of history) {
    if (d > date) break;
    found = p;
  }
  return found;
};

export function replays(a: Analysis, quotes: Record<string, Quote>): Replay[] {
  const series = dailyReturns(a);
  const out: Replay[] = [];
  const specs = [{ id: 'day', name: 'Worst day', days: 1 }, { id: 'week', name: 'Worst week', days: 5 }, { id: 'month', name: 'Worst month', days: 21 }];
  for (const spec of specs) {
    if (series.length <= spec.days) continue;
    let worst = Infinity, end = -1;
    for (let i = spec.days; i < series.length; i += 1) {
      const r = compound(series.slice(i - spec.days + 1, i + 1).map((x) => x.r));
      if (r < worst) { worst = r; end = i; }
    }
    if (end < 0) continue;
    const from = series[end - spec.days].date, to = series[end].date;
    const changes = a.rows.map((h) => {
      const history = quotes[h.symbol]?.history || [];
      const p0 = priceOn(history, from), p1 = priceOn(history, to);
      return { asset_class: h.asset_class, change: p0 && p1 ? h.value * (p1 / p0 - 1) : 0 };
    });
    const byClass = (['equity', 'bond', 'cash', 'alternative'] as AssetClass[])
      .map((c) => ({ asset_class: c, change: changes.filter((x) => x.asset_class === c).reduce((sum, x) => sum + x.change, 0) }))
      .filter((c) => changes.some((x) => x.asset_class === c.asset_class));
    out.push({ id: spec.id, name: spec.name, from, to, change: changes.reduce((sum, x) => sum + x.change, 0), byClass });
  }
  return out;
}

// ---------- Concentration and correlation ----------

export function concentration(a: Analysis) {
  const risky = a.rows.filter((r) => r.asset_class !== 'cash');
  const top = risky.length ? risky.reduce((m, r) => (r.weight > m.weight ? r : m), risky[0]) : null;
  const classes = a.allocation.filter((c) => c.asset_class !== 'cash' && c.value > 0);
  const topClass = classes.length ? classes.reduce((m, c) => (c.pct > m.pct ? c : m), classes[0]) : null;
  const hhi = a.rows.reduce((sum, r) => sum + (r.weight / 100) ** 2, 0);
  return { top, topClass, effective: hhi ? 1 / hhi : 0 };
}

export function correlations(a: Analysis, quotes: Record<string, Quote>) {
  const calendar = new Set(a.growthLine.map((p) => p.date));
  const symbols = a.rows.filter((r) => (quotes[r.symbol]?.history.length || 0) > 30).map((r) => r.symbol);
  const rets = new Map(symbols.map((s) => {
    const h = quotes[s].history;
    const m = new Map<string, number>();
    for (let i = 1; i < h.length; i += 1) if (calendar.has(h[i][0])) m.set(h[i][0], h[i][1] / h[i - 1][1] - 1);
    return [s, m];
  }));
  const pair = (x: string, y: string) => {
    if (x === y) return 1;
    const mx = rets.get(x)!, my = rets.get(y)!;
    const dates = Array.from(mx.keys()).filter((d) => my.has(d));
    if (dates.length < 20) return null;
    const xs = dates.map((d) => mx.get(d)!), ys = dates.map((d) => my.get(d)!);
    const ax = mean(xs), ay = mean(ys);
    let sxy = 0, sxx = 0, syy = 0;
    for (let i = 0; i < xs.length; i += 1) { sxy += (xs[i] - ax) * (ys[i] - ay); sxx += (xs[i] - ax) ** 2; syy += (ys[i] - ay) ** 2; }
    return sxx && syy ? sxy / Math.sqrt(sxx * syy) : null;
  };
  return { symbols, matrix: symbols.map((x) => symbols.map((y) => pair(x, y))) };
}

// ---------- Limits and alerts ----------

export type LimitCheck = {
  key: LimitKey; label: string; line: string; kind: 'max' | 'min';
  actual: number | null; limit: number | null; utilisation: number | null;
  status: 'none' | 'na' | 'ok' | 'near' | 'breach'; unit: '%' | 'months';
};

export const LIMIT_LABEL: Record<LimitKey, string> = {
  var: '1-day value at risk',
  holding: 'Largest single holding',
  class: 'Largest asset class',
  cash_months: 'Cash buffer',
  floating: 'Floating-rate borrowing'
};

export function checkLimits(limits: Limits | null, input: {
  varPct: number | null; topHolding: number | null; topClass: number | null; cashMonths: number | null; floatingPct: number | null;
}): LimitCheck[] {
  const l = limits || ({} as Partial<Limits>);
  const make = (key: LimitKey, line: string, kind: 'max' | 'min', unit: '%' | 'months', actual: number | null, raw: number | null | undefined): LimitCheck => {
    const limit = raw === null || raw === undefined ? null : Number(raw);
    if (limit === null) return { key, label: LIMIT_LABEL[key], line, kind, unit, actual, limit, utilisation: null, status: 'none' };
    if (actual === null) return { key, label: LIMIT_LABEL[key], line, kind, unit, actual, limit, utilisation: null, status: 'na' };
    const utilisation = kind === 'max'
      ? (limit ? (actual / limit) * 100 : actual > 0 ? 999 : 0)
      : (actual === Infinity ? 0 : actual > 0 ? (limit / actual) * 100 : 999);
    const breach = kind === 'max' ? actual > limit : actual < limit;
    return { key, label: LIMIT_LABEL[key], line, kind, unit, actual, limit, utilisation, status: breach ? 'breach' : utilisation >= NEAR ? 'near' : 'ok' };
  };
  return [
    make('var', 'Historical, 95% confidence, as a share of investments', 'max', '%', input.varPct, l.max_var_pct),
    make('holding', 'As a share of investments, not counting cash and T-bill funds', 'max', '%', input.topHolding, l.max_holding_pct),
    make('class', 'As a share of investments, not counting cash and T-bills', 'max', '%', input.topClass, l.max_class_pct),
    make('cash_months', 'Months of money going out that cash in the bank covers', 'min', 'months', input.cashMonths, l.min_cash_months),
    make('floating', 'As a share of all borrowing', 'max', '%', input.floatingPct, l.max_floating_pct)
  ];
}

const rank = (s: 'near' | 'breach') => (s === 'breach' ? 2 : 1);

export type Alert = LimitCheck & { severity: 'near' | 'breach'; lastAck: Ack | null; worse: boolean };

// Open alerts: every limit at 80% or more. One marked handled stays hidden unless it has become a
// breach, has used 5 more points of the limit, or was handled more than 30 days ago.
export function alerts(checks: LimitCheck[], acks: Ack[], now = Date.now()): { open: Alert[]; hidden: Alert[] } {
  const open: Alert[] = [], hidden: Alert[] = [];
  for (const c of checks) {
    if (c.status !== 'near' && c.status !== 'breach') continue;
    const severity = c.status;
    const lastAck = acks.find((k) => k.alert_key === c.key) || null;
    const fresh = lastAck && now - new Date(lastAck.acked_at).getTime() < ACK_DAYS * 86400000;
    const covered = !!(fresh && rank(lastAck!.severity) >= rank(severity) && (c.utilisation ?? 0) <= Number(lastAck!.utilisation) + WORSE_BY);
    const alert = { ...c, severity, lastAck, worse: !!lastAck && fresh === true && !covered };
    (covered ? hidden : open).push(alert);
  }
  open.sort((x, y) => rank(y.severity) - rank(x.severity) || (y.utilisation ?? 0) - (x.utilisation ?? 0));
  return { open, hidden };
}

export const classLabel = (c: AssetClass) => CLASS_LABEL[c];
export type { Analysis };
