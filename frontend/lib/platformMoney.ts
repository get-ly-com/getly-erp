import { rpc } from './db';
import type { Env } from './platformAdmin';

// Where monthly revenue came from and went, what customers cost to win and serve, and contract price history.
// Platform admins with two-step sign-in only; the database refuses everyone else. Amounts are US dollars.
const call = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params, false);

// The small-number rule (platform.kpi_ratio): value is null when fewer than 5 accounts stand behind it.
export type Ratio = { num: number; den: number; accounts: number; small: boolean; value: number | null };

// The data-minimum gate (platform.kpi_gate): value is null until every need is met.
export type Gate = { status: 'ok' | 'not_enough'; value: number | null; needs: string[]; kind: 'actual' | 'estimate'; parts: Record<string, number | null> };

export type BridgeMonth = {
  month: string; end_day: string; partial: boolean;
  start: number; new: number; expansion: number; contraction: number; churn: number; reactivation: number; end: number;
  recount_end: number | null; off_by: number | null; internal_off_by: number; continuity_off_by: number | null; recount_pending: boolean;
  start_accounts: number; end_accounts: number; new_accounts: number; expanded_accounts: number; contracted_accounts: number;
  churned_accounts: number; reactivated_accounts: number;
  grr: Ratio; nrr: Ratio; logo_churn: Ratio; arpa: Ratio;
};

export type MoveKind = 'new' | 'expansion' | 'contraction' | 'churn' | 'reactivation';

export type Movements = {
  environment: Env;
  as_of: string | null;
  rebuilding_from: string | null;
  months: BridgeMonth[];
  trailing_12: { from_month: string; to_month: string; kept_accounts: number; grr: Ratio; nrr: Ratio };
  cohorts: { cohort: string; on_or_before: boolean; accounts: number; start_mrr: number;
    cells: { month: string; kept: number; mrr: number; nrr: Ratio; grr: Ratio }[] }[];
  movers: { month: string; tenant_id: string; company: string; kind: MoveKind; start_usd: number; end_usd: number; amount_usd: number }[];
};

export type CostLine = 'hosting' | 'ai' | 'payment_fees' | 'support' | 'sales' | 'marketing' | 'other';

export type EconMonth = {
  month: string; complete: boolean; revenue: number; subscription: number; ai_charge: number;
  ai_cost: number; ai_cost_source: 'entered' | 'metered'; cost_of_revenue: number; assumed_zero: CostLine[];
  gross_margin: Gate;
} & Record<'hosting' | 'payment_fees' | 'support' | 'sales' | 'marketing' | 'other', number | null>;

export type UnitEconomics = {
  environment: Env;
  as_of: string | null;
  months: EconMonth[];
  gross_margin_3m: Gate;
  arpa: Ratio;
  cac: Gate;
  cac_payback_months: Gate;
  ltv: Gate;
};

export type CostMonth = {
  month: string;
  lines: Partial<Record<CostLine, { amount: number; note: string | null; set_at: string }>>;
  total: number | null;
  bank_spend: number | null;
};

export type ContractVersion = {
  version: number; effective_on: string | null; kind: 'backfill' | 'initial' | 'save' | 'change' | 'correction';
  plan_name: string; currency: string; list_monthly: number; monthly: number; usd_rate: number; monthly_usd: number;
  seats: number | null; status: string; reason: string | null; valid_from: string;
};

export type Billing = {
  connected: boolean; last_event_at: string | null; open_invoices: number; open_invoices_due: number;
  failed_payments_30d: number; unmatched_events: number;
};

export const moneyApi = {
  movements: (env: Env, months = 12) => call<Movements>('platform_money_movements', { p_env: env, p_months: months }),
  unitEconomics: (env: Env, months = 12) => call<UnitEconomics>('platform_unit_economics', { p_env: env, p_months: months }),
  costMonths: (months = 12) => call<CostMonth[]>('platform_cost_months', { p_months: months }),
  saveCost: (month: string, line: CostLine, amount: number | null, note?: string) =>
    call('platform_cost_save', { p_month: month, p_line: line, p_amount: amount, p_note: note || null }),
  versions: (contract: string) => call<{ versions: ContractVersion[]; pauses: { paused_on: string; resumed_on: string | null }[] }>('platform_contract_versions', { p_contract: contract }),
  changeTerms: (p: Record<string, unknown>) => call('platform_contract_change', { p }),
  billing: (env: Env) => call<Billing>('platform_billing', { p_env: env, p_limit: 20 })
};

export const COST_LINES: { key: CostLine; label: string; help: string; cogs: boolean }[] = [
  { key: 'hosting', label: 'Hosting', help: 'Supabase, Vercel, storage, email sending', cogs: true },
  { key: 'ai', label: 'AI providers', help: 'From the providers’ invoices. Left blank, the metered cost is used.', cogs: true },
  { key: 'payment_fees', label: 'Payment fees', help: 'Card and bank fees on what customers paid', cogs: true },
  { key: 'support', label: 'Support', help: 'People and tools spent on helping customers', cogs: true },
  { key: 'sales', label: 'Sales', help: 'People, travel and tools spent on winning customers', cogs: false },
  { key: 'marketing', label: 'Marketing', help: 'Ads, content, events', cogs: false },
  { key: 'other', label: 'Other', help: 'Anything else (not used in the profit numbers)', cogs: false }
];

export const MOVE_LABEL: Record<MoveKind, string> = {
  new: 'New', expansion: 'Upgrade', contraction: 'Downgrade', churn: 'Left or paused', reactivation: 'Came back'
};

const money = (n: number) => {
  const v = Math.round(n * 100) / 100;
  return v.toLocaleString('en-US', { style: 'currency', currency: 'USD', minimumFractionDigits: v % 1 ? 2 : 0, maximumFractionDigits: 2 });
};
export const usd0 = money;

export function monthLabel(ym: string) {
  const [y, m] = ym.split('-').map(Number);
  if (!y || !m) return ym;
  return new Date(Date.UTC(y, m - 1, 1)).toLocaleString('en-GB', { month: 'short', year: 'numeric', timeZone: 'UTC' });
}

const plural = (n: number, one: string, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;

// A ratio as the screen shows it. Under 5 accounts the counts are shown, never a percentage.
export function ratioText(r: Ratio | null | undefined, as: 'pct' | 'usd' | 'count' = 'pct'): { main: string; detail: string } {
  if (!r || r.accounts === 0) return { main: '—', detail: 'No paying companies at the start' };
  if (r.small || r.value == null) {
    if (as === 'count') return { main: `${r.num} of ${r.den}`, detail: `Under 5 companies: counts, not a percentage` };
    if (as === 'usd') return { main: money(r.num), detail: `Across ${plural(r.accounts, 'company', 'companies')}; under 5, no average` };
    return { main: `${money(r.num)} of ${money(r.den)}`, detail: `${plural(r.accounts, 'company', 'companies')}; under 5, no percentage` };
  }
  if (as === 'usd') return { main: money(r.value), detail: `${money(r.num)} ÷ ${plural(r.accounts, 'company', 'companies')}` };
  const pct = Math.round(r.value * 1000) / 10;
  return { main: `${pct}%`, detail: as === 'count' ? `${r.num} of ${r.den} companies` : `${money(r.num)} of ${money(r.den)} · ${plural(r.accounts, 'company', 'companies')}` };
}

// Does the month's bridge add up? It is checked against the daily revenue number kept for that day, against the sum of
// companies, and against the previous month's end. Any difference is shown, never hidden.
export function bridgeCheck(m: BridgeMonth): { state: 'ok' | 'off' | 'pending'; offBy: number; text: string } {
  const diffs = [m.off_by ?? 0, m.internal_off_by, m.continuity_off_by ?? 0];
  const worst = diffs.reduce((a, b) => (Math.abs(b) > Math.abs(a) ? b : a), 0);
  if (Math.abs(worst) >= 0.005) {
    if (m.recount_pending && Math.abs(m.internal_off_by) < 0.005 && Math.abs(m.continuity_off_by ?? 0) < 0.005) {
      return { state: 'pending', offBy: worst, text: 'Being checked: the daily numbers for this month are being recalculated' };
    }
    return { state: 'off', offBy: worst, text: `Does not add up: off by ${money(Math.abs(worst))}` };
  }
  return { state: 'ok', offBy: 0, text: m.off_by == null ? 'Adds up (no daily number kept to check against)' : 'Adds up to the cent' };
}

export function bridgeSteps(m: BridgeMonth) {
  return [
    { key: 'start', label: 'Start', amount: m.start, sign: 0 as const },
    { key: 'new', label: 'New', amount: m.new, sign: 1 as const, count: m.new_accounts },
    { key: 'expansion', label: 'Upgrades', amount: m.expansion, sign: 1 as const, count: m.expanded_accounts },
    { key: 'reactivation', label: 'Came back', amount: m.reactivation, sign: 1 as const, count: m.reactivated_accounts },
    { key: 'contraction', label: 'Downgrades', amount: m.contraction, sign: -1 as const, count: m.contracted_accounts },
    { key: 'churn', label: 'Left or paused', amount: m.churn, sign: -1 as const, count: m.churned_accounts },
    { key: 'end', label: 'End', amount: m.end, sign: 0 as const }
  ];
}

// One sentence at the top of the screen.
export function movementsHeadline(d: Movements): string {
  const last = d.months[d.months.length - 1];
  if (!last || (!last.end && !last.start && d.months.every((m) => !m.end && !m.start))) return '$0 a month. No signed contracts yet, so nothing has moved.';
  const net = last.end - last.start;
  const when = last.partial ? 'so far this month' : `in ${monthLabel(last.month)}`;
  if (!net) return `${money(last.end)} a month, unchanged ${when}.`;
  return `${money(last.end)} a month, ${net > 0 ? 'up' : 'down'} ${money(Math.abs(net))} ${when}.`;
}

// The database writes its "still needed" notes with finance short forms; the screen spells them out
const PLAIN: [RegExp, string][] = [
  [/\bCAC\b/g, 'The cost to win a customer'], [/\bARPA\b/g, 'Average revenue per customer'], [/\bLTV\b/g, 'customer value']
];
export const plainNeed = (need: string) => PLAIN.reduce((text, [short, words]) => text.replace(short, words), need);

// A gated number, formatted, or the reason it is withheld.
export function gateText(g: Gate | null | undefined, as: 'pct' | 'usd' | 'months'): { value: string | null; needs: string[]; kind: string } {
  if (!g) return { value: null, needs: ['Not loaded'], kind: 'actual' };
  if (g.status !== 'ok' || g.value == null) return { value: null, needs: g.needs.length ? g.needs.map(plainNeed) : ['Not enough data yet'], kind: g.kind };
  const v = g.value;
  const value = as === 'pct' ? `${Math.round(v * 1000) / 10}%` : as === 'usd' ? money(v) : `${Math.round(v * 10) / 10} months`;
  return { value, needs: [], kind: g.kind };
}

export function econHeadline(u: UnitEconomics): string {
  const shown = [u.gross_margin_3m, u.cac, u.cac_payback_months, u.ltv].filter((g) => g.status === 'ok').length;
  if (!shown) return 'Not enough data yet. Each number below says what it needs.';
  if (shown === 4) return 'All four numbers have enough data.';
  return `${shown} of 4 numbers have enough data; the others say what they need.`;
}

// Cost form: one line for one month. Blank amount clears the line ("not entered" is different from 0).
export function costProblems(v: { month: string; amount: string; note?: string }, today = new Date()): Record<string, string> {
  const out: Record<string, string> = {};
  if (!/^\d{4}-(0[1-9]|1[0-2])$/.test(v.month.trim())) out.month = 'Like 2026-12.';
  else {
    const thisMonth = `${today.getUTCFullYear()}-${String(today.getUTCMonth() + 1).padStart(2, '0')}`;
    if (v.month.trim() > thisMonth) out.month = 'That month has not started.';
  }
  const a = v.amount.trim();
  if (a !== '' && !(Number.isFinite(Number(a)) && Number(a) >= 0 && Number(a) < 1e9)) out.amount = 'Enter 0 or more in US dollars, or leave blank to clear.';
  if ((v.note || '').length > 500) out.note = '500 characters at most.';
  return out;
}

// Contract terms change form (platform_contract_change).
export function termsProblems(v: { kind: string; effective_on: string; monthly: string; list_monthly: string; seats: string; reason: string },
  starts_on: string | null, today: string): Record<string, string> {
  const out: Record<string, string> = {};
  const money0 = (s: string) => s.trim() === '' || (Number.isFinite(Number(s)) && Number(s) >= 0);
  if (v.kind === 'change') {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(v.effective_on)) out.effective_on = 'Choose the first day of the new terms.';
    else if (v.effective_on > today) out.effective_on = 'That day has not come yet. Save the change on the day it starts.';
    else if (starts_on && v.effective_on < starts_on) out.effective_on = 'The change is before the contract started.';
  }
  if (!money0(v.monthly)) out.monthly = 'Enter 0 or more.';
  if (!money0(v.list_monthly)) out.list_monthly = 'Enter 0 or more.';
  if (v.seats.trim() !== '' && !(Number.isInteger(Number(v.seats)) && Number(v.seats) >= 1)) out.seats = 'A whole number from 1.';
  if (v.reason.trim().length < 3) out.reason = 'Say why the terms changed.';
  if (!v.monthly.trim() && !v.list_monthly.trim() && !v.seats.trim()) out.monthly = 'Change the price, the price asked or the seats.';
  return out;
}

// A cohort cell as text: percentage from 5 companies, counts below that.
export function cohortCell(c: { kept: number; mrr: number; nrr: Ratio }, size: number): string {
  if (c.nrr.small || c.nrr.value == null) return `${c.kept} of ${size}`;
  return `${Math.round(c.nrr.value * 1000) / 10}%`;
}
