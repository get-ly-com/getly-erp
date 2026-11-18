// Treasury, worked out from the company's books (treasury.overview) and live market data
// (/api/finance/market). Everything here is plain arithmetic on those two, so it can be tested
// by hand: the forecast is opening cash, plus what customers are expected to pay, minus bills,
// interest and loan repayments, week by week.

export type CashAccount = { id: string; code: string; name: string; balance: number; last_movement: string | null; last_statement: string | null };
export type Item = {
  direction: 'in' | 'out'; id: string; number: string; party: string; due_date: string; days_late: number;
  expected_date: string; base_open: number; currency: string; open_amount: number;
};
export type Facility = {
  id: string; lender: string; kind: 'term_loan' | 'revolver' | 'overdraft' | 'note' | 'lease';
  limit_amount: number | null; drawn: number; rate_type: 'fixed' | 'floating'; rate: number; maturity: string | null; notes: string | null;
};
export type Hedge = { id: string; currency: string; side: 'sell' | 'buy'; notional: number; contract_rate: number; value_date: string; counterparty: string | null };
export type Overview = {
  base: string; as_of: string; min_cash: number; cash: CashAccount[]; items: Item[];
  customers_with_history: number; facilities: Facility[]; hedges: Hedge[];
};
export type Market = {
  fx: { base: string; date: string; from: string; rates: Record<string, number>; change30: Record<string, number>; history: Record<string, number[]> } | null;
  curve: { date: string; points: { tenor: string; yld: number; change: number }[] } | null;
  sofr: { rate: number; date: string; source?: string } | null;
  errors: string[];
  fetched_at: string;
};

export const KIND_LABEL: Record<Facility['kind'], string> = {
  term_loan: 'Term loan', revolver: 'Credit line', overdraft: 'Overdraft', note: 'Note', lease: 'Lease'
};
// Borrowing the company can still draw on
export const isLine = (f: Facility) => f.kind === 'revolver' || f.kind === 'overdraft';

const DAY = 86400000;
export const parseDay = (value: string) => new Date(`${value}T00:00:00Z`);
export const toDay = (date: Date) => date.toISOString().slice(0, 10);
export const addDays = (date: Date, days: number) => new Date(date.getTime() + days * DAY);
export const daysBetween = (from: string, to: string) => Math.round((parseDay(to).getTime() - parseDay(from).getTime()) / DAY);

// The annual rate a facility costs today: fixed, or SOFR plus the margin
export const effectiveRate = (f: Facility, sofr: number | null) => (f.rate_type === 'fixed' ? Number(f.rate) : (sofr ?? NaN) + Number(f.rate));

export type WeekFlow = { label: string; party: string; amount: number; kind: 'receipt' | 'bill' | 'interest' | 'repayment'; overdue?: boolean };
export type Week = { start: string; end: string; opening: number; receipts: number; payments: number; net: number; closing: number; flows: WeekFlow[] };

// Thirteen weeks from the Monday of this week. Overdue bills are paid in week one. Overdue invoices
// are counted in week one only when collectOverdue is on; otherwise they are left out (the cautious view).
export function forecast(o: Overview, sofr: number | null, collectOverdue: boolean): Week[] {
  const today = parseDay(o.as_of);
  const monday = addDays(today, -((today.getUTCDay() + 6) % 7));
  let running = o.cash.reduce((sum, c) => sum + Number(c.balance), 0);
  const weeks: Week[] = [];

  for (let w = 0; w < 13; w += 1) {
    const start = addDays(monday, w * 7);
    const end = addDays(start, 6);
    const inWeek = (d: string) => d >= toDay(start) && d <= toDay(end);
    const flows: WeekFlow[] = [];

    for (const item of o.items) {
      const overdue = item.expected_date < toDay(monday);
      const due = overdue ? w === 0 : inWeek(item.expected_date);
      if (!due) continue;
      if (item.direction === 'in' && overdue && !collectOverdue) continue;
      flows.push({
        label: item.number,
        party: item.party,
        amount: item.direction === 'in' ? Number(item.base_open) : -Number(item.base_open),
        kind: item.direction === 'in' ? 'receipt' : 'bill',
        overdue
      });
    }

    for (const f of o.facilities) {
      const rate = effectiveRate(f, sofr);
      // Interest is paid at each month end. A floating rate without today's SOFR is skipped rather than guessed.
      for (let d = start; d <= end; d = addDays(d, 1)) {
        const isMonthEnd = addDays(d, 1).getUTCDate() === 1;
        if (isMonthEnd && Number(f.drawn) > 0 && Number.isFinite(rate)) {
          flows.push({ label: 'Interest', party: f.lender, amount: -(Number(f.drawn) * rate) / 100 / 12, kind: 'interest' });
        }
      }
      if (f.maturity && inWeek(f.maturity) && Number(f.drawn) > 0) {
        flows.push({ label: `${KIND_LABEL[f.kind]} due`, party: f.lender, amount: -Number(f.drawn), kind: 'repayment' });
      }
    }

    const receipts = flows.filter((f) => f.amount > 0).reduce((sum, f) => sum + f.amount, 0);
    const payments = flows.filter((f) => f.amount < 0).reduce((sum, f) => sum - f.amount, 0);
    const opening = running;
    running += receipts - payments;
    weeks.push({ start: toDay(start), end: toDay(end), opening, receipts, payments, net: receipts - payments, closing: running, flows });
  }
  return weeks;
}

// Foreign-currency money owed to and by the company, what hedges cover, and the value at today's rates.
// rates are units of each currency per one unit of the base (as the ECB publishes them).
export type Exposure = {
  currency: string; receivable: number; payable: number; net: number; hedged: number; unhedged: number;
  spot: number | null; baseValue: number | null; coverPct: number; hedgeValue: number | null;
};

export function exposures(o: Overview, rates: Record<string, number> | null): Exposure[] {
  const currencies = new Set<string>();
  o.items.forEach((i) => i.currency !== o.base && currencies.add(i.currency));
  o.hedges.forEach((h) => currencies.add(h.currency));

  return Array.from(currencies).sort().map((currency) => {
    const receivable = o.items.filter((i) => i.currency === currency && i.direction === 'in').reduce((s, i) => s + Number(i.open_amount), 0);
    const payable = o.items.filter((i) => i.currency === currency && i.direction === 'out').reduce((s, i) => s + Number(i.open_amount), 0);
    const net = receivable - payable;
    // A sell hedge covers a long position (money coming in), a buy hedge a short one
    const hedged = o.hedges.filter((h) => h.currency === currency).reduce((s, h) => s + (h.side === 'sell' ? Number(h.notional) : -Number(h.notional)), 0);
    const spot = rates?.[currency] ? 1 / rates[currency] : null;
    const hedgeValue = spot === null ? null : o.hedges.filter((h) => h.currency === currency)
      .reduce((s, h) => s + Number(h.notional) * (h.side === 'sell' ? Number(h.contract_rate) - spot : spot - Number(h.contract_rate)), 0);
    return {
      currency, receivable, payable, net, hedged,
      unhedged: net - hedged,
      spot,
      baseValue: spot === null ? null : net * spot,
      coverPct: net === 0 ? 0 : Math.max(0, Math.min(150, (hedged / net) * 100)),
      hedgeValue
    };
  });
}

export const money = (value: number, currency: string, digits = 0) =>
  new Intl.NumberFormat('en-US', { style: 'currency', currency, maximumFractionDigits: digits, minimumFractionDigits: digits }).format(value || 0);

export const compact = (value: number, currency: string) =>
  new Intl.NumberFormat('en-US', { style: 'currency', currency, notation: 'compact', maximumFractionDigits: Math.abs(value) >= 1e6 ? 2 : 1 }).format(value || 0);

export const shortDay = (value: string) =>
  parseDay(value).toLocaleDateString('en-US', { month: 'short', day: 'numeric', timeZone: 'UTC' });

// Currencies most companies trade in, shown on the rates board
export const MAJORS = ['EUR', 'GBP', 'JPY', 'CAD', 'AUD', 'CHF', 'CNY', 'INR', 'MXN', 'SGD', 'HKD', 'USD'];

// The full server forecast (payroll, leases, recurring, adjustments) in this file's Week shape, so scores and
// agents read the same numbers as the cash cockpit. Returns null when it isn't available.
export function cockpitWeeks(cockpit: { forecast?: { weeks?: any[] } } | null | undefined): Week[] | null {
  const full = cockpit?.forecast?.weeks;
  if (!full || full.length < 2) return null;
  return full.map((w) => ({ start: String(w.start), end: String(w.end), opening: Number(w.opening), receipts: Number(w.receipts),
    payments: Number(w.receipts) - Number(w.net), net: Number(w.net), closing: Number(w.closing), flows: [] }));
}
