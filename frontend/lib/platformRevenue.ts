import { rpc } from './db';
import type { Env } from './platformAdmin';

// What ErpJoy earns, keeps and has signed, and the contracts behind it. Platform admins with two-step sign-in only; the
// database refuses everyone else. Amounts are US dollars unless a row says otherwise.
const call = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params, false);

export type ContractStatus = 'quote' | 'trial' | 'active' | 'paused' | 'cancelled' | 'lost';

export type RevenueSummary = {
  environment: Env;
  as_of: string | null;
  rebuilding_from: string | null;
  money: { mrr: number; mrr_30d_ago: number; arr: number; signed_not_live: number; series: { month: string; mrr: number }[] };
  keep: { ai_charge: number; ai_cost: number; ai_margin: number; ai_margin_pct: number | null; ai_charge_prev: number; ai_cost_prev: number };
  locked: { active_contracts: number; churned_this_month: number; churned_mrr_this_month: number; nrr_pct: number | null };
  price: { list_mrr: number; actual_mrr: number; discount_pct: number | null };
  next: {
    quotes_out: number; quotes_out_usd: number; trials: number;
    signups_30d: number; signups_prev_30d: number; activated_30d: number; activated_prev_30d: number;
    funnel: { signed_up: number; activated: number; contract: number };
  };
  cash: { month: string | null; cash: number | null; spend: number | null; avg_spend_3m: number | null; runway_months: number | null };
  trust: { open_incidents: number; incidents_30d: number };
  by_country: { country: string; signups: number | null; activated: number | null; mrr: number }[];
  customers: {
    id: string; tenant_id: string; company: string; plan_name: string; status: ContractStatus; currency: string;
    monthly: number; list_monthly: number; monthly_usd: number; starts_on: string | null;
    ai_cost_month: number; ai_charge_month: number; margin_month: number;
  }[];
};

export type Contract = {
  id: string; tenant_id: string; company: string; environment: Env; plan_name: string; currency: string;
  list_monthly: number; monthly: number; usd_rate: number; status: ContractStatus;
  quoted_on: string | null; signed_on: string | null; starts_on: string | null; ends_on: string | null;
  end_reason: string | null; note: string | null; updated_at: string;
  // Seats are optional; paused_on is the first unpaid day while paused
  seats?: number | null; paused_on?: string | null;
};

export const revenueApi = {
  summary: (env: Env) => call<RevenueSummary>('platform_founder', { p_env: env }),
  contracts: () => call<Contract[]>('platform_contracts', { p_limit: 200 }),
  saveContract: (p: Record<string, unknown>) => call<Contract>('platform_contract_save', { p }),
  setEnv: (tenant: string, env: Env, reason: string) => call('platform_set_company_env', { p_tenant: tenant, p_env: env, p_reason: reason }),
  saveCash: (month: string, spend: number, cash: number, note?: string) =>
    call('platform_cash_save', { p_month: month, p_spend: spend, p_cash: cash, p_note: note || null })
};

export const STATUS_LABEL: Record<ContractStatus, string> = {
  quote: 'Quote sent', trial: 'Trial', active: 'Active', paused: 'Paused', cancelled: 'Cancelled', lost: 'Lost'
};

// Which status a contract may move to (the same rule as platform.contract_move_ok). Anything signed ends by
// cancelling, so churn always sees it and the paid history is never wiped.
export function allowedStatuses(from: ContractStatus | null): ContractStatus[] {
  switch (from) {
    case 'quote': return ['quote', 'trial', 'active', 'lost'];
    case 'trial': return ['trial', 'active', 'lost'];
    case 'active': return ['active', 'paused', 'cancelled'];
    case 'paused': return ['paused', 'active', 'cancelled'];
    case 'cancelled': return ['cancelled'];
    case 'lost': return ['lost'];
    default: return ['quote', 'trial', 'active', 'cancelled', 'lost'];
  }
}

// Change against the previous period. No base means no percentage, never "infinity".
export function change(now: number, before: number): { pct: number | null; word: 'up' | 'down' | 'flat' | 'new' | 'none' } {
  if (!before) return { pct: null, word: now ? 'new' : 'none' };
  const pct = Math.round(((now - before) / before) * 1000) / 10;
  return { pct, word: pct > 0 ? 'up' : pct < 0 ? 'down' : 'flat' };
}

export function changeLine(now: number, before: number, period = 'previous 30 days') {
  const c = change(now, before);
  if (c.word === 'none') return `None in the ${period} either`;
  if (c.word === 'new') return `None in the ${period}`;
  if (c.word === 'flat') return `Same as the ${period}`;
  return `${c.word === 'up' ? 'Up' : 'Down'} ${Math.abs(c.pct!)}% on the ${period}`;
}

export function funnelSteps(f: { signed_up: number; activated: number; contract: number }) {
  const share = (n: number) => (f.signed_up ? Math.round((n / f.signed_up) * 1000) / 10 : null);
  return [
    { label: 'Signed up', n: f.signed_up, pct: share(f.signed_up) },
    { label: 'Did real work', n: f.activated, pct: share(f.activated) },
    { label: 'Under contract', n: f.contract, pct: share(f.contract) }
  ];
}

export function runwayLine(c: { cash: number | null; runway_months: number | null }) {
  if (c.cash == null) return 'Enter month-end cash and spend to see how long the money lasts';
  if (c.runway_months == null) return 'No spend entered yet';
  return `${c.runway_months} months at the last 3 months of spend`;
}

export type ContractForm = Record<'tenant_id' | 'plan_name' | 'currency' | 'list_monthly' | 'monthly' | 'usd_rate' | 'status' | 'signed_on' | 'starts_on' | 'ends_on' | 'end_reason', string>;

// The same rules the database enforces, checked before sending so problems show next to the field
export function contractProblems(v: ContractForm): Record<string, string> {
  const out: Record<string, string> = {};
  const money = (s: string) => s.trim() !== '' && Number.isFinite(Number(s)) && Number(s) >= 0;
  if (!v.tenant_id) out.tenant_id = 'Choose a company.';
  if (!v.plan_name.trim()) out.plan_name = 'Name the plan.';
  if (!/^[A-Za-z]{3}$/.test(v.currency.trim())) out.currency = 'Use the 3-letter code, like AED or USD.';
  if (!money(v.list_monthly)) out.list_monthly = 'Enter 0 or more.';
  if (!money(v.monthly)) out.monthly = 'Enter 0 or more.';
  if (!(Number(v.usd_rate) > 0)) out.usd_rate = 'Enter how many US dollars one unit is worth, more than 0.';
  const signed = ['active', 'paused', 'cancelled'].includes(v.status);
  if (signed && !v.signed_on) out.signed_on = 'A signed contract needs the signing date.';
  if (signed && !v.starts_on) out.starts_on = 'A signed contract needs a start date.';
  if (['cancelled', 'lost'].includes(v.status) && !v.end_reason.trim()) out.end_reason = 'Say why it ended.';
  if (v.status === 'cancelled' && !v.ends_on) out.ends_on = 'Enter the last day.';
  else if (v.ends_on && v.starts_on && v.ends_on < v.starts_on) out.ends_on = 'The end is before the start.';
  return out;
}
