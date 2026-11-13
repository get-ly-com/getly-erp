// Portfolio analytics from the company's own positions (treasury.portfolio) and live prices
// (/api/finance/quotes). Risk and return figures use today's holdings over the past year of daily
// prices ("look-through"): what this portfolio would have done had it been held all year. That is
// the standard way to measure the risk you are carrying now, and it is labelled as such on screen.

export type AssetClass = 'equity' | 'bond' | 'cash' | 'alternative';
export const CLASS_LABEL: Record<AssetClass, string> = { equity: 'Equities', bond: 'Bonds', cash: 'Cash and T-bills', alternative: 'Alternatives' };
export const CLASSES: AssetClass[] = ['equity', 'bond', 'cash', 'alternative'];

export type Position = {
  symbol: string; name: string | null; asset_class: AssetClass; quantity: number; cost: number;
  avg_cost: number | null; realised: number; first_trade: string;
};
export type Trade = { id: string; symbol: string; side: 'buy' | 'sell'; quantity: number; price: number; fees: number; trade_date: string; note: string | null };
export type PortfolioData = { base: string; as_of: string; benchmark: string; positions: Position[]; trades: Trade[]; targets: Partial<Record<AssetClass, number>> };
export type Quote = { symbol: string; name: string | null; type: string | null; currency: string | null; price: number; prev: number | null; time: string | null; history: [string, number][] };

export type Row = Position & {
  price: number | null; value: number; weight: number; dayChange: number; dayPct: number;
  unrealised: number; unrealisedPct: number; ret1y: number | null; vol: number | null; beta: number | null;
};

const mean = (xs: number[]) => xs.reduce((a, b) => a + b, 0) / (xs.length || 1);
const std = (xs: number[]) => {
  const m = mean(xs);
  return Math.sqrt(xs.reduce((a, b) => a + (b - m) ** 2, 0) / Math.max(1, xs.length - 1));
};
const covariance = (a: number[], b: number[]) => {
  const ma = mean(a), mb = mean(b);
  return a.reduce((sum, x, i) => sum + (x - ma) * (b[i] - mb), 0) / Math.max(1, a.length - 1);
};
const compound = (rs: number[]) => rs.reduce((g, r) => g * (1 + r), 1) - 1;

// Daily returns keyed by the later date
function returns(history: [string, number][]) {
  const out = new Map<string, number>();
  for (let i = 1; i < history.length; i += 1) out.set(history[i][0], history[i][1] / history[i - 1][1] - 1);
  return out;
}

export function analyse(data: PortfolioData, quotes: Record<string, Quote>, rfPct: number | null) {
  const held = data.positions.filter((p) => Number(p.quantity) > 0);
  const bench = quotes[data.benchmark];
  const benchRets = bench ? returns(bench.history) : new Map<string, number>();
  const calendar = bench ? bench.history.slice(1).map(([d]) => d) : [];

  const base = held.map((p) => {
    const q = quotes[p.symbol];
    const price = q?.price ?? null;
    const value = price !== null ? Number(p.quantity) * price : Number(p.cost); // no price: carried at cost
    const prev = q?.prev ?? price;
    return { p, q, price, value, dayChange: price !== null && prev ? Number(p.quantity) * (price - prev) : 0 };
  });
  const total = base.reduce((sum, r) => sum + r.value, 0);

  const holdingRets = new Map(base.map((r) => [r.p.symbol, r.q ? returns(r.q.history) : new Map<string, number>()]));

  const rows: Row[] = base.map(({ p, q, price, value, dayChange }) => {
    const rets = holdingRets.get(p.symbol)!;
    const paired = calendar.filter((d) => rets.has(d) && benchRets.has(d));
    const own = paired.map((d) => rets.get(d)!);
    const mkt = paired.map((d) => benchRets.get(d)!);
    const history = q?.history || [];
    return {
      ...p,
      quantity: Number(p.quantity), cost: Number(p.cost), realised: Number(p.realised),
      price, value,
      weight: total ? (value / total) * 100 : 0,
      dayChange,
      dayPct: value - dayChange ? (dayChange / (value - dayChange)) * 100 : 0,
      unrealised: value - Number(p.cost),
      unrealisedPct: Number(p.cost) ? ((value - Number(p.cost)) / Number(p.cost)) * 100 : 0,
      ret1y: history.length > 200 ? (history[history.length - 1][1] / history[0][1] - 1) * 100 : null,
      vol: own.length > 20 ? std(own) * Math.sqrt(252) * 100 : null,
      beta: own.length > 20 ? covariance(own, mkt) / (std(mkt) ** 2 || 1) : null
    };
  });

  // Today's weights applied to each past day. A holding without a price that day is left out and
  // the other weights are scaled up, so a missing day doesn't read as a loss.
  const series: { date: string; port: number; bench: number }[] = [];
  for (const d of calendar) {
    let weighted = 0, weight = 0;
    for (const r of rows) {
      const ret = holdingRets.get(r.symbol)?.get(d);
      if (ret === undefined) continue;
      weighted += r.weight * ret;
      weight += r.weight;
    }
    if (weight > 0 && benchRets.has(d)) series.push({ date: d, port: weighted / weight, bench: benchRets.get(d)! });
  }
  const port = series.map((x) => x.port);
  const mkt = series.map((x) => x.bench);

  const window = (days: number) => ({ port: compound(port.slice(-days)) * 100, bench: compound(mkt.slice(-days)) * 100 });
  const year = data.as_of.slice(0, 4);
  const ytd = series.filter((x) => x.date.startsWith(year));
  const periods = [
    { period: '1M', ...window(21) },
    { period: '3M', ...window(63) },
    { period: '6M', ...window(126) },
    { period: 'YTD', port: compound(ytd.map((x) => x.port)) * 100, bench: compound(ytd.map((x) => x.bench)) * 100 },
    { period: '1Y', ...window(252) }
  ];

  let peak = 1, growth = 1, maxDrawdown = 0;
  const growthLine = series.map((x, i) => {
    growth *= 1 + x.port;
    peak = Math.max(peak, growth);
    maxDrawdown = Math.min(maxDrawdown, growth / peak - 1);
    return { date: x.date, port: growth * 100, bench: 100 * mkt.slice(0, i + 1).reduce((g, r) => g * (1 + r), 1) };
  });

  const annualReturn = port.length ? ((1 + compound(port)) ** (252 / port.length) - 1) * 100 : 0;
  const vol = port.length > 20 ? std(port) * Math.sqrt(252) * 100 : 0;
  const beta = port.length > 20 ? covariance(port, mkt) / (std(mkt) ** 2 || 1) : 0;
  const benchAnnual = mkt.length ? ((1 + compound(mkt)) ** (252 / mkt.length) - 1) * 100 : 0;
  const rf = rfPct ?? 0;
  const sorted = [...port].sort((a, b) => a - b);
  const cut = Math.max(1, Math.floor(sorted.length * 0.05));
  const var95 = sorted.length ? -sorted[cut - 1] * total : 0;
  const cvar95 = sorted.length ? -mean(sorted.slice(0, cut)) * total : 0;

  const allocation = CLASSES.map((c) => {
    const value = rows.filter((r) => r.asset_class === c).reduce((sum, r) => sum + r.value, 0);
    const pct = total ? (value / total) * 100 : 0;
    const target = Number(data.targets[c] ?? 0);
    return { asset_class: c, value, pct, target, drift: pct - target, trade: (target / 100) * total - value };
  }).filter((a) => a.value > 0 || a.target > 0);

  return {
    rows: rows.sort((a, b) => b.value - a.value),
    total,
    cost: rows.reduce((sum, r) => sum + r.cost, 0),
    dayChange: rows.reduce((sum, r) => sum + r.dayChange, 0),
    unrealised: rows.reduce((sum, r) => sum + r.unrealised, 0),
    realised: data.positions.reduce((sum, p) => sum + Number(p.realised), 0),
    allocation,
    periods,
    growthLine,
    days: series.length,
    risk: {
      annualReturn, vol, beta, benchAnnual,
      sharpe: vol ? (annualReturn - rf) / vol : 0,
      alpha: annualReturn - (rf + beta * (benchAnnual - rf)),
      maxDrawdown: maxDrawdown * 100,
      var95, cvar95, rf
    },
    unpriced: rows.filter((r) => r.price === null).map((r) => r.symbol)
  };
}
