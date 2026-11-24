// Capital markets demo: sample book data and the pricing maths behind the Finance pages.
// Everything here is illustrative. Nothing is read from or sent to the server.

// ---------- Formatting ----------

export const usd = (value: number, digits = 0) =>
  new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD', maximumFractionDigits: digits, minimumFractionDigits: digits }).format(value);

// $12.4K, $3.25M, $1.20B
export const big = (value: number, digits = 2) => {
  const sign = value < 0 ? '-' : '';
  const n = Math.abs(value);
  if (n >= 1e9) return `${sign}$${(n / 1e9).toFixed(digits)}B`;
  if (n >= 1e6) return `${sign}$${(n / 1e6).toFixed(digits)}M`;
  if (n >= 1e3) return `${sign}$${(n / 1e3).toFixed(1)}K`;
  return `${sign}$${n.toFixed(0)}`;
};

export const pct = (value: number, digits = 2, signed = false) =>
  `${signed && value > 0 ? '+' : ''}${value.toFixed(digits)}%`;

export const signedBig = (value: number, digits = 2) => `${value > 0 ? '+' : ''}${big(value, digits)}`;

export const tone = (value: number) => (value > 0 ? 'up' : value < 0 ? 'down' : 'flat');

// Trading desk is live: see pages/dashboard/finance/index.tsx and the treasury.desk database functions.

// Portfolio is live: see lib/portfolio.ts and the treasury.portfolio database function.

// Risk is live: see lib/risk.ts and the treasury.risk_overview database function.

// Treasury is live: see lib/treasury.ts and the treasury.overview database function.

// Fixed income is live: see lib/bonds.ts and the treasury.bond_overview database function.

// Price change for a parallel yield move, with the convexity adjustment
export const priceChange = (duration: number, convexity: number, bp: number) => {
  const dy = bp / 10000;
  return (-duration * dy + 0.5 * convexity * 100 * dy * dy) * 100;
};

// ---------- Risk maths ----------

const sorted = (values: number[]) => [...values].sort((a, b) => a - b);

export const historicalVaR = (returns: number[], confidence = 0.95) => {
  const list = sorted(returns);
  return -list[Math.floor((1 - confidence) * list.length)];
};

export const conditionalVaR = (returns: number[], confidence = 0.95) => {
  const list = sorted(returns);
  const tail = list.slice(0, Math.max(1, Math.floor((1 - confidence) * list.length) + 1));
  return -tail.reduce((sum, r) => sum + r, 0) / tail.length;
};

export const maxDrawdown = (returns: number[]) => {
  let peak = 1, value = 1, worst = 0;
  for (const r of returns) {
    value *= 1 + r;
    peak = Math.max(peak, value);
    worst = Math.min(worst, value / peak - 1);
  }
  return worst;
};

// ---------- Options maths ----------

// Standard normal CDF (Abramowitz and Stegun 26.2.17)
export const normCdf = (x: number) => {
  const t = 1 / (1 + 0.2316419 * Math.abs(x));
  const d = 0.3989422804014327 * Math.exp((-x * x) / 2);
  const p = d * t * (0.31938153 + t * (-0.356563782 + t * (1.781477937 + t * (-1.821255978 + t * 1.330274429))));
  return x > 0 ? 1 - p : p;
};
export const normPdf = (x: number) => 0.3989422804014327 * Math.exp((-x * x) / 2);

export type OptionInput = { S: number; K: number; T: number; r: number; sigma: number; type: 'call' | 'put' };

export const blackScholes = ({ S, K, T, r, sigma, type }: OptionInput) => {
  const t = Math.max(T, 1e-6);
  const v = Math.max(sigma, 1e-6);
  const d1 = (Math.log(S / K) + (r + (v * v) / 2) * t) / (v * Math.sqrt(t));
  const d2 = d1 - v * Math.sqrt(t);
  const disc = Math.exp(-r * t);
  const price = type === 'call' ? S * normCdf(d1) - K * disc * normCdf(d2) : K * disc * normCdf(-d2) - S * normCdf(-d1);
  const delta = type === 'call' ? normCdf(d1) : normCdf(d1) - 1;
  const gamma = normPdf(d1) / (S * v * Math.sqrt(t));
  const vega = (S * normPdf(d1) * Math.sqrt(t)) / 100; // per 1 vol point
  const thetaYear = type === 'call'
    ? (-S * normPdf(d1) * v) / (2 * Math.sqrt(t)) - r * K * disc * normCdf(d2)
    : (-S * normPdf(d1) * v) / (2 * Math.sqrt(t)) + r * K * disc * normCdf(-d2);
  const rho = (type === 'call' ? K * t * disc * normCdf(d2) : -K * t * disc * normCdf(-d2)) / 100; // per 1%
  return { price, delta, gamma, vega, theta: thetaYear / 365, rho, d1, d2 };
};

// Cox-Ross-Rubinstein binomial tree, American or European
export const binomial = ({ S, K, T, r, sigma, type }: OptionInput, steps = 100, american = true) => {
  const dt = Math.max(T, 1e-6) / steps;
  const u = Math.exp(sigma * Math.sqrt(dt));
  const d = 1 / u;
  const p = (Math.exp(r * dt) - d) / (u - d);
  const disc = Math.exp(-r * dt);
  const payoff = (price: number) => (type === 'call' ? Math.max(price - K, 0) : Math.max(K - price, 0));
  let values = Array.from({ length: steps + 1 }, (_, i) => payoff(S * u ** (steps - i) * d ** i));
  for (let step = steps - 1; step >= 0; step--) {
    values = values.slice(0, step + 1).map((_, i) => {
      const held = disc * (p * values[i] + (1 - p) * values[i + 1]);
      return american ? Math.max(held, payoff(S * u ** (step - i) * d ** i)) : held;
    });
  }
  return { price: values[0], u, d, p };
};
