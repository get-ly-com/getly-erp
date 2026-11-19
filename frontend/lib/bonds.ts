// Bond maths for the Fixed income screens. Everything is worked out from the holding's own terms
// (coupon, frequency, maturity, day count) and the live US Treasury par curve, so each number can
// be checked by hand. Prices are per 100 of face value unless the name says otherwise.
//
// Conventions
//   * Coupon dates run back from maturity in steps of 12 / frequency months. A maturity on the last
//     day of a month keeps every coupon on a month end (the end-of-month rule).
//   * Yield to maturity uses the street convention: compounded at the coupon frequency, with a
//     fractional first period. Instruments that pay once at maturity (T-bills, most CDs) are quoted
//     on a semi-annual bond-equivalent basis so they line up with the Treasury curve.
//   * The market price discounts each cash flow at the Treasury spot rate for its date plus the
//     holding's spread. Spot rates are bootstrapped from the Treasury par yields.

export type IssuerType = 'treasury' | 'agency' | 'corporate' | 'municipal' | 'cd';
export type DayCount = 'act/act' | '30/360' | 'act/360' | 'act/365';
export type Frequency = 0 | 1 | 2 | 4 | 12; // 0 pays everything at maturity

export const ISSUER_LABEL: Record<IssuerType, string> = {
  treasury: 'US Treasury', agency: 'Agency', corporate: 'Corporate', municipal: 'Municipal', cd: 'Bank CD'
};
export const FREQ_LABEL: Record<Frequency, string> = {
  0: 'At maturity', 1: 'Once a year', 2: 'Twice a year', 4: 'Every quarter', 12: 'Every month'
};
export const DAY_COUNT_LABEL: Record<DayCount, string> = {
  'act/act': 'Actual/actual (Treasuries)', '30/360': '30/360 (corporates, agencies, munis)', 'act/360': 'Actual/360', 'act/365': 'Actual/365 (CDs)'
};

export type Holding = {
  id: string; name: string; identifier: string | null; issuer_type: IssuerType; rating: string | null;
  coupon: number; frequency: Frequency; issue_date: string | null; maturity: string; face: number;
  purchase_date: string; purchase_price: number; day_count: DayCount; spread_bp: number; notes: string | null;
};
export type BondEtf = { symbol: string; name: string | null; quantity: number; cost: number };
export type BondBook = { base: string; as_of: string; holdings: Holding[]; etfs: BondEtf[] };

// ---------- Dates ----------
const DAY = 86400000;
const parse = (d: string) => new Date(`${d}T00:00:00Z`);
const iso = (d: Date) => d.toISOString().slice(0, 10);
export const days = (from: string, to: string) => Math.round((parse(to).getTime() - parse(from).getTime()) / DAY);
const lastOfMonth = (y: number, m: number) => new Date(Date.UTC(y, m + 1, 0)).getUTCDate();
const isMonthEnd = (d: string) => { const x = parse(d); return x.getUTCDate() === lastOfMonth(x.getUTCFullYear(), x.getUTCMonth()); };

export function addMonths(d: string, months: number, endOfMonth = false) {
  const x = parse(d);
  const total = x.getUTCFullYear() * 12 + x.getUTCMonth() + months;
  const y = Math.floor(total / 12), m = total - y * 12;
  const day = endOfMonth ? lastOfMonth(y, m) : Math.min(x.getUTCDate(), lastOfMonth(y, m));
  return iso(new Date(Date.UTC(y, m, day)));
}

// 30/360 (US bond basis) day count between two dates
export function days30(from: string, to: string) {
  const a = parse(from), b = parse(to);
  let d1 = a.getUTCDate(), d2 = b.getUTCDate();
  if (d1 === 31) d1 = 30;
  if (d2 === 31 && d1 === 30) d2 = 30;
  return (b.getUTCFullYear() - a.getUTCFullYear()) * 360 + (b.getUTCMonth() - a.getUTCMonth()) * 30 + (d2 - d1);
}

// Year fraction between two dates for simple-interest instruments
export function yearFrac(from: string, to: string, dc: DayCount) {
  if (dc === '30/360') return days30(from, to) / 360;
  if (dc === 'act/360') return days(from, to) / 360;
  return days(from, to) / (dc === 'act/365' ? 365 : 365.25);
}

// ---------- Cash flows ----------
export type Flow = { date: string; coupon: number; principal: number; amount: number };

// All coupon dates from maturity back to the last one on or before the settlement date
export function couponDates(maturity: string, frequency: Frequency, settle: string) {
  const step = 12 / frequency;
  const eom = isMonthEnd(maturity);
  const out: string[] = [maturity];
  for (let k = 1; k < 2000; k += 1) {
    const d = addMonths(maturity, -step * k, eom);
    out.unshift(d);
    if (d <= settle) break;
  }
  return out; // out[0] is the previous coupon date (or earlier), the rest are still to come
}

type Schedule = { prev: string | null; next: string | null; flows: Flow[]; accrued: number; periodFrac: number };

// Remaining cash flows per 100 face from settlement, plus accrued interest per 100
export function schedule(h: Pick<Holding, 'coupon' | 'frequency' | 'maturity' | 'day_count' | 'issue_date' | 'purchase_date'>, settle: string): Schedule {
  const c = Number(h.coupon);
  if (settle >= h.maturity) return { prev: null, next: null, flows: [], accrued: 0, periodFrac: 0 };
  if (Number(h.frequency) === 0) {
    // One payment at maturity: face plus simple interest from issue (T-bills have no coupon)
    const start = h.issue_date || h.purchase_date;
    const interest = c ? c * yearFrac(start, h.maturity, h.day_count) : 0;
    const accrued = c ? c * yearFrac(start, settle < start ? start : settle, h.day_count) : 0;
    return { prev: start, next: h.maturity, flows: [{ date: h.maturity, coupon: interest, principal: 100, amount: 100 + interest }], accrued, periodFrac: 0 };
  }
  const f = Number(h.frequency) as Exclude<Frequency, 0>;
  const dates = couponDates(h.maturity, f, settle);
  const prev = dates[0], next = dates[1];
  const per = c / f;
  const flows = dates.slice(1).map((d) => ({ date: d, coupon: per, principal: d === h.maturity ? 100 : 0, amount: per + (d === h.maturity ? 100 : 0) }));
  // A bond bought before its first coupon accrues from the issue date
  const accrualStart = h.issue_date && h.issue_date > prev ? h.issue_date : prev;
  let accrued: number;
  let periodFrac: number; // fraction of the current period still to run, settle to next coupon
  if (h.day_count === '30/360') {
    accrued = per * (days30(accrualStart, settle) / (360 / f));
    periodFrac = Math.max(0, days30(settle, next) / (360 / f));
  } else if (h.day_count === 'act/act') {
    accrued = per * (days(accrualStart, settle) / days(prev, next));
    periodFrac = days(settle, next) / days(prev, next);
  } else {
    const basis = h.day_count === 'act/360' ? 360 : 365;
    accrued = c * (days(accrualStart, settle) / basis);
    periodFrac = days(settle, next) / days(prev, next);
  }
  return { prev, next, flows, accrued, periodFrac };
}

// Time in years from settlement to each flow (actual/365.25 for discounting off the curve)
const yearsTo = (settle: string, date: string) => days(settle, date) / 365.25;

// ---------- Yield based measures ----------
export type Measures = { dirty: number; clean: number; accrued: number; macaulay: number; modified: number; convexity: number; dv01: number };

// Periods to each flow for the yield formula, and the compounding frequency used
function periods(h: Holding, sched: Schedule, settle: string) {
  if (Number(h.frequency) === 0) return { f: 2, t: sched.flows.map((fl) => 2 * yearsTo(settle, fl.date)) };
  return { f: Number(h.frequency), t: sched.flows.map((_, k) => sched.periodFrac + k) };
}

// Price and risk from a yield to maturity (in %, e.g. 4.5)
export function fromYield(h: Holding, yieldPct: number, settle: string): Measures {
  const sched = schedule(h, settle);
  const { f, t } = periods(h, sched, settle);
  const y = yieldPct / 100;
  const g = 1 + y / f;
  let dirty = 0, mac = 0, conv = 0;
  sched.flows.forEach((fl, k) => {
    const pv = fl.amount / g ** t[k];
    dirty += pv;
    mac += (t[k] / f) * pv;
    conv += (fl.amount * t[k] * (t[k] + 1)) / g ** (t[k] + 2);
  });
  const macaulay = dirty ? mac / dirty : 0;
  return {
    dirty, clean: dirty - sched.accrued, accrued: sched.accrued,
    macaulay, modified: macaulay / g,
    convexity: dirty ? conv / (dirty * f * f) : 0,
    dv01: dirty ? (macaulay / g) * dirty * 0.0001 : 0 // per 100 face for a 1bp move
  };
}

// Yield to maturity (%) from a clean price: Newton's method, with bisection if it wanders
export function yieldFromPrice(h: Holding, clean: number, settle: string) {
  const sched = schedule(h, settle);
  if (!sched.flows.length) return NaN;
  const target = clean + sched.accrued;
  const price = (y: number) => fromYield(h, y, settle).dirty;
  let y = Number(h.coupon) || 4;
  for (let i = 0; i < 50; i += 1) {
    const p = price(y);
    const diff = p - target;
    if (Math.abs(diff) < 1e-10) return y;
    const slope = (price(y + 0.0001) - price(y - 0.0001)) / 0.0002;
    const next = y - diff / slope;
    if (!Number.isFinite(next) || next < -50 || next > 200) break;
    y = next;
  }
  let lo = -20, hi = 100;
  for (let i = 0; i < 200; i += 1) {
    const mid = (lo + hi) / 2;
    if (price(mid) > target) lo = mid; else hi = mid;
  }
  return (lo + hi) / 2;
}

// ---------- The Treasury curve ----------
export type CurvePoint = { tenor: string; yld: number };
const TENOR_YEARS: Record<string, number> = {
  '1M': 1 / 12, '1.5M': 1.5 / 12, '2M': 2 / 12, '3M': 0.25, '4M': 4 / 12, '6M': 0.5,
  '1Y': 1, '2Y': 2, '3Y': 3, '5Y': 5, '7Y': 7, '10Y': 10, '20Y': 20, '30Y': 30
};
export const tenorYears = (tenor: string) => TENOR_YEARS[tenor];

function interp(xs: number[], ys: number[], x: number) {
  if (x <= xs[0]) return ys[0];
  if (x >= xs[xs.length - 1]) return ys[ys.length - 1];
  let i = 1;
  while (xs[i] < x) i += 1;
  return ys[i - 1] + ((ys[i] - ys[i - 1]) * (x - xs[i - 1])) / (xs[i] - xs[i - 1]);
}

export type SpotCurve = { t: number[]; z: number[] }; // z: spot rates in %, semi-annual compounding

// Bootstrap spot rates from par yields. Bills (one year and under) are zero coupon already. Past
// a year, par yields are interpolated on a half-year grid and each new discount factor solves a
// par bond priced at 100: 100 = c/2 * sum(DF) + (100 + c/2) * DF_n.
export function bootstrap(points: CurvePoint[]): SpotCurve {
  const pts = points.map((p) => ({ t: TENOR_YEARS[p.tenor], y: p.yld })).filter((p) => p.t && Number.isFinite(p.y)).sort((a, b) => a.t - b.t);
  if (!pts.length) return { t: [], z: [] };
  const pt = pts.map((p) => p.t), py = pts.map((p) => p.y);
  const t: number[] = [], z: number[] = [];
  pts.filter((p) => p.t < 0.5).forEach((p) => { t.push(p.t); z.push(p.y); });
  const df: number[] = [];
  const last = pt[pt.length - 1];
  for (let n = 1; n * 0.5 <= last + 1e-9; n += 1) {
    const tn = n * 0.5;
    const c = interp(pt, py, tn) / 100;
    let d: number;
    if (tn <= 1) d = 1 / (1 + c / 2) ** (2 * tn);
    else d = (1 - (c / 2) * df.reduce((a, b) => a + b, 0)) / (1 + c / 2);
    df.push(d);
    t.push(tn);
    z.push(200 * (d ** (-1 / (2 * tn)) - 1));
  }
  return { t, z };
}

export const spotAt = (curve: SpotCurve, years: number) => interp(curve.t, curve.z, years);

// Value per 100 face, discounting each flow at the spot rate for its date plus spread and shift (bp)
export function priceOffCurve(h: Holding, curve: SpotCurve, settle: string, shiftBp = 0) {
  const sched = schedule(h, settle);
  const dirty = sched.flows.reduce((sum, fl) => {
    const yrs = yearsTo(settle, fl.date);
    const r = (spotAt(curve, yrs) + (Number(h.spread_bp) + shiftBp) / 100) / 100;
    return sum + fl.amount / (1 + r / 2) ** (2 * yrs);
  }, 0);
  return { dirty, clean: dirty - sched.accrued, accrued: sched.accrued };
}

// ---------- One holding, everything the screen shows ----------
export type Analysed = Holding & Measures & {
  marked: boolean; // priced off the live curve (false: carried at purchase price)
  ytm: number; ytmAtCost: number; value: number; accruedValue: number; costValue: number; unrealised: number;
  dv01Value: number; next: string | null; flows: Flow[]; years: number;
};

export function analyseHolding(h: Holding, settle: string, curve: SpotCurve | null): Analysed {
  const sched = schedule(h, settle);
  const marked = !!curve && curve.t.length > 0;
  const clean = marked ? priceOffCurve(h, curve!, settle).clean : Number(h.purchase_price);
  const ytm = yieldFromPrice(h, clean, settle);
  const m = fromYield(h, ytm, settle);
  const face = Number(h.face);
  return {
    ...h,
    ...m,
    marked,
    ytm,
    // The yield locked in when it was bought
    ytmAtCost: yieldFromPrice(h, Number(h.purchase_price), h.purchase_date < settle ? h.purchase_date : settle),
    value: (m.dirty * face) / 100,
    accruedValue: (m.accrued * face) / 100,
    costValue: (Number(h.purchase_price) * face) / 100,
    unrealised: ((m.clean - Number(h.purchase_price)) * face) / 100,
    dv01Value: (m.dv01 * face) / 100,
    next: sched.next,
    flows: sched.flows.map((fl) => ({ date: fl.date, coupon: (fl.coupon * face) / 100, principal: (fl.principal * face) / 100, amount: (fl.amount * face) / 100 })),
    years: days(settle, h.maturity) / 365.25
  };
}

// Full repricing of every holding with the whole curve moved by each shift
export function shockTable(holdings: Holding[], curve: SpotCurve, settle: string, shifts: number[]) {
  const base = holdings.reduce((sum, h) => sum + (priceOffCurve(h, curve, settle).dirty * Number(h.face)) / 100, 0);
  return shifts.map((bp) => {
    const value = holdings.reduce((sum, h) => sum + (priceOffCurve(h, curve, settle, bp).dirty * Number(h.face)) / 100, 0);
    return { bp, value, change: value - base, pct: base ? ((value - base) / base) * 100 : 0 };
  });
}

// Price change (%) for a parallel move from duration and convexity: used only for the bond ETFs,
// whose holdings we don't see one by one
export const approxChange = (modified: number, convexity: number, bp: number) => {
  const dy = bp / 10000;
  return (-modified * dy + 0.5 * convexity * dy * dy) * 100;
};

// Weighted by market value
export const weighted = (rows: { value: number }[], pick: (r: any) => number) => {
  const total = rows.reduce((sum, r) => sum + r.value, 0);
  return total ? rows.reduce((sum, r) => sum + r.value * pick(r), 0) / total : 0;
};
