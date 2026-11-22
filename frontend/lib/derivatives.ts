// Derivatives, worked out from the company's option positions (treasury.deriv_book) and live market
// data: prices and daily history (/api/finance/quotes), the US Treasury curve and ECB FX rates
// (/api/finance/market) and listed option quotes (/api/finance/options).
// Pricing uses the Black-Scholes and binomial maths in lib/finance.ts, extended for a dividend yield.

import { OptionInput, binomial, blackScholes } from '@/lib/finance';

export type OptionType = 'call' | 'put';
export type DerivPosition = {
  id: string; symbol: string; option_type: OptionType; side: 'long' | 'short'; contracts: number; multiplier: number;
  strike: number; expiry: string; premium: number; trade_date: string; note: string | null;
};
export type Forward = { id: string; currency: string; side: 'sell' | 'buy'; notional: number; contract_rate: number; value_date: string; counterparty: string | null };
export type Holding = { symbol: string; name: string | null; asset_class: 'equity' | 'bond' | 'cash' | 'alternative'; quantity: number };
export type DerivBook = { base: string; as_of: string; positions: DerivPosition[]; forwards: Forward[]; holdings: Holding[] };
export type CurvePoint = { tenor: string; yld: number; change: number };

const YEAR_MS = 365 * 86400000;

// Years from now to the close (about 21:00 UTC) on the expiry date; zero once it has passed
export const yearsTo = (expiry: string, now = Date.now()) => Math.max(0, (Date.parse(`${expiry}T21:00:00Z`) - now) / YEAR_MS);
export const daysTo = (date: string, now = Date.now()) => Math.ceil((Date.parse(`${date}T21:00:00Z`) - now) / 86400000);
export const addDaysIso = (days: number, from = Date.now()) => new Date(from + days * 86400000).toISOString().slice(0, 10);

const TENOR_YEARS: Record<string, number> = { '1M': 1 / 12, '2M': 2 / 12, '3M': 0.25, '4M': 4 / 12, '6M': 0.5, '1Y': 1, '2Y': 2, '3Y': 3, '5Y': 5, '7Y': 7, '10Y': 10, '20Y': 20, '30Y': 30 };

// The Treasury par yield at a given time to expiry, straight-line between published tenors and
// flat beyond the ends, as a continuously compounded rate (what Black-Scholes expects)
export function rateAt(points: CurvePoint[] | null | undefined, years: number): number | null {
  const list = (points || []).filter((p) => TENOR_YEARS[p.tenor] !== undefined).map((p) => ({ t: TENOR_YEARS[p.tenor], y: p.yld })).sort((a, b) => a.t - b.t);
  if (!list.length) return null;
  let y = list[0].y;
  if (years >= list[list.length - 1].t) y = list[list.length - 1].y;
  else if (years > list[0].t) {
    const i = list.findIndex((p) => p.t >= years);
    const a = list[i - 1], b = list[i];
    y = a.y + ((b.y - a.y) * (years - a.t)) / (b.t - a.t);
  }
  return Math.log(1 + y / 100);
}

// Black-Scholes with a continuous dividend yield q: price the option on S·e^(-qT), then carry the
// Greeks back to the real share price. Theta picks up the qS·delta term from the dividend.
export function priceOption(input: OptionInput, q = 0) {
  const T = Math.max(input.T, 1e-6);
  const carry = Math.exp(-q * T);
  const base = blackScholes({ ...input, S: input.S * carry, T });
  return {
    ...base,
    delta: base.delta * carry,
    gamma: base.gamma * carry * carry,
    theta: base.theta + (base.delta * q * input.S * carry) / 365
  };
}

// Cox-Ross-Rubinstein tree. Without a dividend yield this is lib/finance's binomial; with one, the
// risk-neutral up-probability uses e^((r-q)dt) so early exercise of calls is valued correctly.
export function binomialTree(input: OptionInput, q = 0, steps = 150, american = true) {
  if (!q) return binomial(input, steps, american);
  const { S, K, T, r, sigma, type } = input;
  const dt = Math.max(T, 1e-6) / steps;
  const u = Math.exp(sigma * Math.sqrt(dt));
  const d = 1 / u;
  const p = (Math.exp((r - q) * dt) - d) / (u - d);
  const disc = Math.exp(-r * dt);
  const payoff = (price: number) => (type === 'call' ? Math.max(price - K, 0) : Math.max(K - price, 0));
  let values = Array.from({ length: steps + 1 }, (_, i) => payoff(S * u ** (steps - i) * d ** i));
  for (let step = steps - 1; step >= 0; step--) {
    const next = new Array(step + 1);
    for (let i = 0; i <= step; i++) {
      const held = disc * (p * values[i] + (1 - p) * values[i + 1]);
      next[i] = american ? Math.max(held, payoff(S * u ** (step - i) * d ** i)) : held;
    }
    values = next;
  }
  return { price: values[0], u, d, p };
}

// The volatility that makes Black-Scholes match a quoted price (bisection, 0.5% to 500%)
export function impliedVol(price: number, input: Omit<OptionInput, 'sigma'>, q = 0): number | null {
  const intrinsic = input.type === 'call'
    ? Math.max(0, input.S * Math.exp(-q * input.T) - input.K * Math.exp(-input.r * input.T))
    : Math.max(0, input.K * Math.exp(-input.r * input.T) - input.S * Math.exp(-q * input.T));
  if (!(price > intrinsic) || input.T <= 0) return null;
  let lo = 0.005, hi = 5;
  if (priceOption({ ...input, sigma: hi }, q).price < price) return null;
  for (let i = 0; i < 80; i++) {
    const mid = (lo + hi) / 2;
    if (priceOption({ ...input, sigma: mid }, q).price > price) hi = mid; else lo = mid;
  }
  return (lo + hi) / 2;
}

export const intrinsic = (type: OptionType, S: number, K: number) => (type === 'call' ? Math.max(S - K, 0) : Math.max(K - S, 0));

// ---------- Realised volatility ----------

export const logReturns = (closes: number[]) => closes.slice(1).map((c, i) => Math.log(c / closes[i]));

const stdev = (xs: number[]) => {
  const m = xs.reduce((a, b) => a + b, 0) / (xs.length || 1);
  return Math.sqrt(xs.reduce((a, b) => a + (b - m) ** 2, 0) / Math.max(1, xs.length - 1));
};

// Annualised standard deviation of the last `window` daily log returns
export function realisedVol(closes: number[], window: number): number | null {
  const r = logReturns(closes);
  if (r.length < Math.min(window, 10)) return null;
  return stdev(r.slice(-window)) * Math.sqrt(252);
}

const quantile = (sorted: number[], p: number) => {
  const i = (sorted.length - 1) * p;
  const lo = Math.floor(i), hi = Math.ceil(i);
  return sorted[lo] + (sorted[hi] - sorted[lo]) * (i - lo);
};

export type ConeRow = { window: number; current: number; min: number; q25: number; median: number; q75: number; max: number; samples: number };

// For each window, realised vol over every rolling window in the history: where today sits against
// the lowest, middle and highest it has been
export function volCone(closes: number[], windows = [10, 30, 60, 90, 180]): ConeRow[] {
  const r = logReturns(closes);
  return windows.filter((w) => r.length >= w + 20).map((w) => {
    const vols: number[] = [];
    for (let end = w; end <= r.length; end++) vols.push(stdev(r.slice(end - w, end)) * Math.sqrt(252));
    const sorted = [...vols].sort((a, b) => a - b);
    return {
      window: w, current: vols[vols.length - 1], min: sorted[0], q25: quantile(sorted, 0.25),
      median: quantile(sorted, 0.5), q75: quantile(sorted, 0.75), max: sorted[sorted.length - 1], samples: vols.length
    };
  });
}

// ---------- Listed options ----------

export type OptionQuote = { strike: number; bid: number | null; ask: number | null; last: number | null; iv: number | null; volume: number | null; oi: number | null };
export type Chain = { expiry: string; calls: OptionQuote[]; puts: OptionQuote[] };
export type OptionsData = { symbol: string; spot: number; currency: string | null; time: string | null; dividendYield: number | null; expirations: string[]; chains: Chain[] };

// Middle of the bid and ask, only when both sides are quoted and the spread is sane
export const mid = (o: OptionQuote | undefined) =>
  o && o.bid && o.ask && o.bid > 0 && o.ask >= o.bid && o.ask <= o.bid * 3 + 0.1 ? (o.bid + o.ask) / 2 : null;

export type SmilePoint = { strike: number; moneyness: number; iv: number; type: OptionType; mid: number };

// Implied vol from the mid price of out-of-the-money options (puts below the share price, calls above),
// which are the liquid side of the chain
export function smile(chain: Chain, spot: number, r: number, q: number): SmilePoint[] {
  const T = yearsTo(chain.expiry);
  if (T <= 0) return [];
  const points: SmilePoint[] = [];
  const add = (o: OptionQuote, type: OptionType) => {
    const m = mid(o);
    if (m === null) return;
    const iv = impliedVol(m, { S: spot, K: o.strike, T, r, type }, q);
    if (iv !== null && iv > 0.02 && iv < 3) points.push({ strike: o.strike, moneyness: o.strike / spot, iv, type, mid: m });
  };
  chain.puts.filter((o) => o.strike < spot).forEach((o) => add(o, 'put'));
  chain.calls.filter((o) => o.strike >= spot).forEach((o) => add(o, 'call'));
  return points.sort((a, b) => a.strike - b.strike);
}

// At-the-money implied vol: straight line between the two smile points either side of the share price
export function atmVol(points: SmilePoint[], spot: number): number | null {
  if (!points.length) return null;
  const above = points.find((p) => p.strike >= spot);
  const below = [...points].reverse().find((p) => p.strike < spot);
  if (above && below) return below.iv + ((above.iv - below.iv) * (spot - below.strike)) / (above.strike - below.strike);
  return (above || below)!.iv;
}

// ---------- Positions ----------

export type Valued = DerivPosition & {
  spot: number | null; T: number; expired: boolean; sigma: number | null; r: number;
  value: number | null;        // per share, today (model) or at expiry (settled)
  marketMid: number | null; marketIv: number | null;
  sign: 1 | -1; shares: number;
  marketValue: number | null;  // signed, whole position
  pnl: number | null;          // signed, against premium paid or received
  delta$: number; gamma: number; vega: number; theta: number;
};

export function valuePosition(p: DerivPosition, opts: {
  spot: number | null; closes: [string, number][]; sigma: number | null; r: number; q: number; chainQuote?: OptionQuote | null;
}): Valued {
  const sign = p.side === 'long' ? 1 : -1;
  const shares = Number(p.contracts) * Number(p.multiplier);
  const K = Number(p.strike);
  const T = yearsTo(p.expiry);
  const expired = T <= 0;
  const zero = { delta$: 0, gamma: 0, vega: 0, theta: 0 };
  let value: number | null = null;
  let greeks = zero;
  let spot = opts.spot;

  if (expired) {
    // Settled on the closing price on (or just before) the expiry date
    const close = [...opts.closes].reverse().find(([d]) => d <= p.expiry);
    spot = close ? close[1] : null;
    value = spot !== null ? intrinsic(p.option_type, spot, K) : null;
  } else if (spot !== null && opts.sigma !== null) {
    const g = priceOption({ S: spot, K, T, r: opts.r, sigma: opts.sigma, type: p.option_type }, opts.q);
    value = g.price;
    greeks = { delta$: g.delta * spot * shares * sign, gamma: g.gamma * shares * sign, vega: g.vega * shares * sign, theta: g.theta * shares * sign };
  }

  const marketMid = !expired ? mid(opts.chainQuote || undefined) : null;
  const marketIv = marketMid !== null && spot !== null ? impliedVol(marketMid, { S: spot, K, T, r: opts.r, type: p.option_type }, opts.q) : null;
  return {
    ...p, contracts: Number(p.contracts), multiplier: Number(p.multiplier), strike: K, premium: Number(p.premium),
    spot, T, expired, sigma: opts.sigma, r: opts.r, value, marketMid, marketIv, sign, shares,
    marketValue: value !== null ? value * shares * sign : null,
    pnl: value !== null ? (value - Number(p.premium)) * shares * sign : null,
    ...greeks
  };
}

export const contractLabel = (p: { symbol: string; expiry: string; strike: number; option_type: OptionType }) =>
  `${p.symbol} ${new Date(`${p.expiry}T00:00:00Z`).toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric', timeZone: 'UTC' })} ${Number(p.strike)} ${p.option_type}`;
