// Shapes returned by the Fix profit functions (migration 3030, schema analytics). Rules only.
export type Evidence = { type: string; id: string; label: string; amount: number; note?: string; link?: string | null };
export type Cause = {
  key: string; title: string; kind: 'profit' | 'cash'; money: number; how: string; category: string;
  evidence: Evidence[]; steps: string[]; measure: { metric: string; direction: 'up' | 'down'; param?: string };
};
export type Diagnosis = {
  enough_data: boolean; base: string; as_of: string; reason?: string | null;
  summary?: { sales_90d: number; sales_prev_90d: number; profit_90d: number; profit_prev_90d: number; gross_margin_pct: number | null; gross_margin_prev_pct: number | null; losing: boolean };
  causes?: Cause[]; skipped?: { key: string; reason: string }[];
};

export type Inputs = {
  price_pct?: number; volume_pct?: number; cost_pct?: number; overhead_pct?: number; payroll_pct?: number;
  headcount_change?: number; collection_days_change?: number; lost_customer?: string | null; added_customers?: number; added_customer_monthly?: number | null;
};
export type Totals = { revenue: number; gross_profit: number; gross_margin_pct: number | null; profit: number; cash_end: number };
export type Projection = {
  enough_data: boolean; currency?: string; inputs?: Inputs;
  monthly?: { base: Record<string, number>; scenario: Record<string, number> };
  cash_effect_month1?: number;
  horizons?: Record<'3' | '6' | '12', { base: Totals; scenario: Totals }>;
  months?: { month: number; base_cash: number; cash: number }[];
  runway?: { base_months: number | null; scenario_months: number | null; base_runs_out_in_month: number | null; scenario_runs_out_in_month: number | null };
  assumptions?: string[]; warnings?: string[];
};
export type Base = {
  base: string; as_of: string; enough_data: boolean; first_sale: string | null;
  monthly: { revenue: number; cost_of_sales: number; payroll: number; depreciation: number; other_costs: number; profit: number };
  gross_margin_pct: number | null; cash: number; receivables: number; overdue: number; payables: number;
  dso: number | null; headcount: number; payroll_per_head: number | null; customers: number; revenue_per_customer: number | null;
};
export type Simulation = { base: Base; customers: { key: string; name: string; monthly: number }[]; result: Projection; reason?: string | null };
export type Scenario = { id: string; name: string; inputs: Inputs; saved: any; updated_at: string };

export type Owner = { id: string; name: string; role: string };
export type TrackItem = {
  id: string; proposal_id: string; title: string; cause_title: string; status: string; owner: string | null;
  due_on: string; review_days: number; review_on: string | null; metric: string; metric_label: string; direction: 'up' | 'down';
  baseline: number | null; target: number | null; expected_amount: number | null; currency: string | null;
  so_far: number | null; checked_at: string | null; actual: number | null; verdict: 'worked' | 'partly' | 'didnt' | null; check_note: string | null;
  expires_at: string | null; executed_at: string | null;
};

// Not deployed yet (function missing) vs a real error
export const notReady = (message: string) => /could not find the function|does not exist|PGRST202|schema cache/i.test(message || '');

export const num = (v: number | null | undefined, digits = 0) =>
  v === null || v === undefined || !Number.isFinite(Number(v)) ? '-' : Number(v).toLocaleString(undefined, { maximumFractionDigits: digits, minimumFractionDigits: digits });

export const isPct = (metric: string) => metric === 'gross_margin_pct';
