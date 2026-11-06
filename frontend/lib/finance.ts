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

// ---------- Trading desk ----------

export type Position = { symbol: string; name: string; qty: number; avgPrice: number; price: number; execution: number };

export const POSITIONS: Position[] = [
  { symbol: 'AAPL', name: 'Apple', qty: 50000, avgPrice: 175.23, price: 178.45, execution: 98.5 },
  { symbol: 'MSFT', name: 'Microsoft', qty: 30000, avgPrice: 420.15, price: 425.8, execution: 99.2 },
  { symbol: 'TSLA', name: 'Tesla', qty: 20000, avgPrice: 245.6, price: 242.15, execution: 97.3 },
  { symbol: 'GOOGL', name: 'Alphabet', qty: 15000, avgPrice: 140.25, price: 142.9, execution: 98.8 }
];

export type Order = { id: number; symbol: string; side: 'Buy' | 'Sell'; qty: number; limit: number; filled: number; avgFill: number | null; status: 'new' | 'partial' | 'filled'; urgency: 'High' | 'Medium' | 'Low' };

export const ORDERS: Order[] = [
  { id: 101, symbol: 'SPY', side: 'Buy', qty: 25000, limit: 450.25, filled: 18750, avgFill: 450.18, status: 'partial', urgency: 'Medium' },
  { id: 102, symbol: 'IVV', side: 'Sell', qty: 15000, limit: 450.5, filled: 15000, avgFill: 450.52, status: 'filled', urgency: 'Low' },
  { id: 103, symbol: 'RSP', side: 'Buy', qty: 10000, limit: 135.75, filled: 0, avgFill: null, status: 'new', urgency: 'High' }
];

export const DESK_RISK = { var1d: 2450000, margin: 425000, leverage: 1.15, concentration: 28.5, beta: 1.08, slippage: -15000, commission: -8500 };

// ---------- Portfolio ----------

export const PORTFOLIO = {
  value: 25450000, dayChange: 312500, ytdChange: 2154300, benchmark: 'S&P 500',
  benchmarkReturn: 18.5, portfolioReturn: 22.3, alpha: 3.8, beta: 1.12, sharpe: 2.15, maxDrawdown: -8.5, volatility: 14.2
};

export const ALLOCATIONS = [
  { name: 'Equities', value: 18815000, pct: 73.9, target: 70 },
  { name: 'Fixed income', value: 4590000, pct: 18.0, target: 20 },
  { name: 'Alternatives', value: 1530000, pct: 6.0, target: 8 },
  { name: 'Cash', value: 515000, pct: 2.1, target: 2 }
];

export const HOLDINGS = [
  { symbol: 'AAPL', name: 'Apple', weight: 12.5, price: 178.45, change: 2.3, sector: 'Technology' },
  { symbol: 'MSFT', name: 'Microsoft', weight: 10.2, price: 425.8, change: 1.8, sector: 'Technology' },
  { symbol: 'JPM', name: 'JPMorgan Chase', weight: 8.1, price: 195.3, change: -0.5, sector: 'Financials' },
  { symbol: 'NVDA', name: 'NVIDIA', weight: 7.8, price: 875.5, change: 5.2, sector: 'Technology' },
  { symbol: 'TSM', name: 'Taiwan Semiconductor', weight: 6.4, price: 92.15, change: 3.1, sector: 'Technology' }
];

export const SECTORS = [
  { sector: 'Technology', value: 8925000, pct: 35, target: 30 },
  { sector: 'Financials', value: 3636000, pct: 14.3, target: 15 },
  { sector: 'Healthcare', value: 3309000, pct: 13, target: 12 },
  { sector: 'Industrials', value: 2545000, pct: 10, target: 10 },
  { sector: 'Utilities', value: 1527000, pct: 6, target: 8 },
  { sector: 'Other', value: 5408000, pct: 21.7, target: 25 }
];

export const PERFORMANCE = [
  { period: '1M', portfolio: 4.2, benchmark: 2.8 },
  { period: '3M', portfolio: 8.5, benchmark: 6.2 },
  { period: '6M', portfolio: 15.3, benchmark: 12.1 },
  { period: 'YTD', portfolio: 22.3, benchmark: 18.5 },
  { period: '1Y', portfolio: 28.7, benchmark: 24.3 }
];

// ---------- Risk ----------

export const LIMITS = [
  { name: '1-day VaR (95%)', current: 2450000, limit: 2500000, kind: 'money' as const },
  { name: 'Margin used', current: 425000, limit: 500000, kind: 'money' as const },
  { name: 'Leverage', current: 1.15, limit: 2.0, kind: 'times' as const },
  { name: 'Single-name concentration', current: 28.5, limit: 30, kind: 'pct' as const },
  { name: 'Counterparty exposure', current: 85300000, limit: 100000000, kind: 'money' as const },
  { name: 'Illiquid assets', current: 45, limit: 60, kind: 'pct' as const }
];

export const RISK_BY_TYPE = [
  { type: 'Market risk', value: 1850000, pct: 45 },
  { type: 'Credit risk', value: 950000, pct: 23 },
  { type: 'Liquidity risk', value: 680000, pct: 16 },
  { type: 'Operational risk', value: 520000, pct: 12 }
];

export const ALERTS = [
  { id: 1, severity: 'Critical', message: 'Concentration risk is at 95% of its limit', action: 'Trim the AAPL position by 5%', time: '2 min ago' },
  { id: 2, severity: 'High', message: '1-day VaR is close to its limit', action: 'Consider reducing gross exposure', time: '5 min ago' },
  { id: 3, severity: 'Medium', message: 'Exposure to one counterparty is at 85%', action: 'Keep an eye on that counterparty', time: '15 min ago' }
];

export const SCENARIOS = [
  { name: 'Base case', change: 0 },
  { name: 'Rates +2%', change: -3.5 },
  { name: 'Rates -2%', change: 3.2 },
  { name: 'Volatility +50%', change: -8.5 },
  { name: 'Credit spreads +100bp', change: -4.2 },
  { name: '2008-style crash', change: -18.5 }
];
export const SCENARIO_BOOK = 100000000;

export const DAILY_RETURNS = [0.012, -0.008, 0.015, -0.005, 0.02, -0.01, 0.018, -0.012, 0.006, 0.009, -0.004, 0.011, -0.015, 0.007, 0.013, -0.006, 0.004, -0.009, 0.016, 0.002];

// ---------- Treasury ----------

export const CASH = [
  { currency: 'USD', balance: 125500000, usdRate: 1, yield: 5.25 },
  { currency: 'EUR', balance: 45300000, usdRate: 1.085, yield: 4.15 },
  { currency: 'GBP', balance: 32100000, usdRate: 1.265, yield: 5.75 },
  { currency: 'JPY', balance: 8900000000, usdRate: 0.00685, yield: 0.1 },
  { currency: 'CHF', balance: 18500000, usdRate: 1.13, yield: 1.85 }
];

export const FORECAST = [
  { day: 'Today', inflows: 45000000, outflows: 32000000 },
  { day: 'Tomorrow', inflows: 28000000, outflows: 52000000 },
  { day: 'Wednesday', inflows: 65000000, outflows: 38000000 },
  { day: 'Thursday', inflows: 35000000, outflows: 45000000 },
  { day: 'Friday', inflows: 72000000, outflows: 55000000 }
];
export const OPENING_CASH = 300500000;

export const DEBT = [
  { instrument: 'Commercial paper', amount: 500000000, maturity: '2027-01-15', rate: 4.85 },
  { instrument: '2-year notes', amount: 750000000, maturity: '2028-06-30', rate: 4.45 },
  { instrument: '5-year bonds', amount: 1200000000, maturity: '2031-03-15', rate: 4.2 },
  { instrument: '10-year bonds', amount: 800000000, maturity: '2036-09-01', rate: 4.15 }
];

export const FX = [
  { pair: 'EUR/USD', position: 45300000, rate: 1.085, hedged: 60, pnl: 185000 },
  { pair: 'GBP/USD', position: 32100000, rate: 1.265, hedged: 45, pnl: -125000 },
  { pair: 'JPY/USD', position: -8900000000, rate: 0.00685, hedged: 80, pnl: 245000 }
];

// ---------- Fixed income ----------

export const BONDS = [
  { name: '10Y US Treasury', coupon: 4.25, maturity: '2034-11-15', price: 98.5, yld: 4.45, duration: 8.2, convexity: 0.68, oas: 0, rating: 'AAA' },
  { name: 'Apple corporate', coupon: 3.75, maturity: '2027-05-20', price: 101.2, yld: 3.15, duration: 1.8, convexity: 0.15, oas: 45, rating: 'AA+' },
  { name: 'JPMorgan senior', coupon: 4.5, maturity: '2029-03-15', price: 102.8, yld: 3.85, duration: 3.5, convexity: 0.28, oas: 85, rating: 'A+' },
  { name: 'Ford high yield', coupon: 5.75, maturity: '2027-06-01', price: 97.3, yld: 6.45, duration: 2.9, convexity: 0.22, oas: 285, rating: 'BB' },
  { name: 'EU sovereign 5Y', coupon: 3.5, maturity: '2029-01-10', price: 100.15, yld: 3.4, duration: 4.2, convexity: 0.35, oas: 25, rating: 'AA' }
];

export const CURVE = [
  { tenor: '1Y', yld: 3.85, change: -0.05 },
  { tenor: '2Y', yld: 4.05, change: -0.08 },
  { tenor: '3Y', yld: 4.15, change: -0.1 },
  { tenor: '5Y', yld: 4.3, change: -0.12 },
  { tenor: '10Y', yld: 4.45, change: -0.15 },
  { tenor: '30Y', yld: 4.55, change: -0.18 }
];

export const SPREADS = [
  { sector: 'US Treasury', oas: 0, change: 0 },
  { sector: 'Financials', oas: 65, change: 3 },
  { sector: 'Technology', oas: 95, change: -5 },
  { sector: 'Healthcare', oas: 78, change: 2 },
  { sector: 'Industrials', oas: 110, change: 8 },
  { sector: 'High yield', oas: 350, change: 25 }
];

// Price change for a parallel yield move, with the convexity adjustment
export const priceChange = (duration: number, convexity: number, bp: number) => {
  const dy = bp / 10000;
  return (-duration * dy + 0.5 * convexity * 100 * dy * dy) * 100;
};

// ---------- Attribution (Brinson-Fachler) ----------

export const ATTRIBUTION = {
  total: 2.45, benchmark: 1.85, alpha: 0.6, allocation: 0.25, selection: 0.35,
  sectors: [
    { name: 'Technology', wt: 35, benchWt: 30, rtn: 3.2, benchRtn: 2.8, allocation: 0.16, selection: 0.12, total: 0.28 },
    { name: 'Financials', wt: 14, benchWt: 15, rtn: 2.1, benchRtn: 1.9, allocation: -0.02, selection: 0.04, total: 0.02 },
    { name: 'Healthcare', wt: 13, benchWt: 12, rtn: 1.8, benchRtn: 1.5, allocation: 0.02, selection: 0.04, total: 0.06 },
    { name: 'Industrials', wt: 10, benchWt: 11, rtn: 2.5, benchRtn: 2.3, allocation: -0.03, selection: 0.03, total: 0 },
    { name: 'Consumer', wt: 9, benchWt: 12, rtn: 1.2, benchRtn: 1.4, allocation: -0.09, selection: -0.05, total: -0.14 },
    { name: 'Energy', wt: 5, benchWt: 8, rtn: 3.5, benchRtn: 3.0, allocation: -0.09, selection: 0.15, total: 0.06 },
    { name: 'Other', wt: 14, benchWt: 12, rtn: 1.5, benchRtn: 1.2, allocation: 0.04, selection: 0.02, total: 0.06 }
  ]
};

export const ASSET_ATTRIBUTION = [
  { asset: 'US equities', weight: 60, rtn: 2.8, benchmark: 2.3, effect: 0.3 },
  { asset: 'Fixed income', weight: 30, rtn: 1.2, benchmark: 1.0, effect: 0.06 },
  { asset: 'Alternatives', weight: 10, rtn: 3.5, benchmark: 2.8, effect: 0.07 }
];

export const CONTRIBUTORS = [
  { holding: 'NVIDIA', weight: 8, rtn: 12.5, contribution: 1.0 },
  { holding: 'Microsoft', weight: 6, rtn: 8.3, contribution: 0.5 },
  { holding: 'Apple', weight: 7, rtn: 5.2, contribution: 0.36 },
  { holding: 'Tesla', weight: 5, rtn: -3.2, contribution: -0.16 }
];

export const CUMULATIVE = [
  { period: 'Jan', portfolio: 2.1, benchmark: 1.5 },
  { period: 'Feb', portfolio: 4.2, benchmark: 3.1 },
  { period: 'Mar', portfolio: 6.5, benchmark: 4.8 },
  { period: 'Apr', portfolio: 7.9, benchmark: 6.0 },
  { period: 'May', portfolio: 10.4, benchmark: 7.8 },
  { period: 'Jun', portfolio: 12.2, benchmark: 9.1 }
];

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

export const EXOTICS = [
  { name: 'Up-and-out barrier', type: 'Call', terms: 'Barrier 160', premium: 8.25, delta: 0.58 },
  { name: 'Asian (average price)', type: 'Call', terms: 'Strike 150', premium: 6.5, delta: 0.52 },
  { name: 'Lookback', type: 'Call', terms: 'Floating, min 140', premium: 12.8, delta: 0.72 },
  { name: 'Swaption 1Y x 5Y', type: 'Payer', terms: 'Strike 2.50%', premium: 0.125, delta: 0.45 }
];

export const VOL_SURFACE = {
  tenors: ['1M', '3M', '6M', '12M'],
  rows: [
    { strike: '80%', vols: [0.38, 0.33, 0.29, 0.26] },
    { strike: '90%', vols: [0.32, 0.28, 0.25, 0.23] },
    { strike: '100%', vols: [0.25, 0.23, 0.22, 0.21] },
    { strike: '110%', vols: [0.28, 0.26, 0.24, 0.23] },
    { strike: '120%', vols: [0.33, 0.3, 0.27, 0.25] }
  ]
};
