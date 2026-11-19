// Planning (FP&A): types and small helpers shared by Plans, Variance and Forecast.
// The numbers come from the planning schema (supabase-migration-072-intelligence.sql).

export type VersionKind = 'budget' | 'forecast' | 'scenario';
export type VersionStatus = 'draft' | 'submitted' | 'approved' | 'locked';
export type Scenario = 'base' | 'upside' | 'downside' | null;

export type VersionSummary = {
  id: string; name: string; kind: VersionKind; scenario: Scenario; status: VersionStatus;
  start_month: string; months: number; cash_overlay: boolean; created_at: string; updated_at: string;
  based_on: string | null; revenue: number; costs: number; drivers: number;
};

export type Account = { id: string; code: string; name: string; type: 'revenue' | 'expense' };
export type CostCentre = { id: string; code: string; name: string };
export type Member = { id: string; email: string };

export type Overview = {
  base: string; role: string; sees_pay: boolean;
  versions: VersionSummary[]; accounts: Account[]; cost_centers: CostCentre[]; members: Member[];
};

export type DriverKind = 'volume_price' | 'fixed' | 'percent_of_revenue' | 'headcount';
export type Driver = {
  id: string; kind: DriverKind; name: string; account_id: string; account: string; account_type: 'revenue' | 'expense';
  cost_center_id: string | null; cost_center: string | null;
  volume: number | null; volume_growth: number; price: number | null; price_growth: number;
  amount: number | null; amount_growth: number; percent: number | null; on_cost: number; total: number | null;
};

export type Cell = { amount: number; source: 'driver' | 'manual' | 'actual' };
export type GridRow = {
  account_id: string; code: string; name: string; type: 'revenue' | 'expense';
  cost_center_id: string | null; cost_center: string | null; cells: Record<string, Cell>; total: number;
};
export type Headcount = {
  id: string; employee_id: string | null; title: string; department: string | null; cost_center_id: string | null;
  cost_center: string | null; kind: 'current' | 'hire' | 'leaving'; annual_cost: number; start_month: string; end_month: string | null;
};

export type VersionDetail = {
  version: VersionSummary & {
    notes: string | null; created_by: string | null; submitted_by: string | null; submitted_at: string | null;
    approved_by: string | null; approved_at: string | null; locked_by: string | null; locked_at: string | null;
  };
  months: string[]; drivers: Driver[]; rows: GridRow[]; headcount: Headcount[] | null; headcount_count: number;
  sees_pay: boolean; people: Record<string, string> | null;
};

export type VarianceNote = { id: string; comment: string; owner_id: string | null; owner: string | null; status: 'open' | 'explained' | 'action'; due_date: string | null; updated_at: string };
export type VarianceRow = {
  account_id: string; code: string; name: string; type: 'revenue' | 'expense'; cost_center_id: string | null; cost_center: string | null;
  plan: number; actual: number; variance: number; variance_pct: number | null; favourable: boolean; notes: VarianceNote[];
};
export type Variance = {
  version: { id: string; name: string; kind: VersionKind; status: VersionStatus };
  from: string; to: string; by: 'account' | 'cost_center'; base: string; rows: VarianceRow[];
  totals: { revenue_plan: number; revenue_actual: number; costs_plan: number; costs_actual: number };
};

export const KIND_LABEL: Record<VersionKind, string> = { budget: 'Budget', forecast: 'Forecast', scenario: 'Scenario' };
export const SCENARIO_LABEL: Record<string, string> = { base: 'Base', upside: 'Upside', downside: 'Downside' };
export const STATUS_LABEL: Record<VersionStatus, string> = { draft: 'Draft', submitted: 'Waiting for approval', approved: 'Approved', locked: 'Locked' };
// Pill classes from the shared design: grey draft, amber waiting, green approved, muted locked
export const STATUS_PILL: Record<VersionStatus, string> = { draft: 'draft', submitted: 'pending', approved: 'approved', locked: 'closed' };
export const DRIVER_LABEL: Record<DriverKind, string> = {
  volume_price: 'Volume times price', fixed: 'Monthly amount', percent_of_revenue: 'Percent of sales', headcount: 'Headcount from HR'
};
export const NOTE_STATUS: Record<string, string> = { open: 'Open', explained: 'Explained', action: 'Action needed' };

export const money = (value: number | string | null | undefined, currency = 'USD', digits = 0) =>
  new Intl.NumberFormat(undefined, { style: 'currency', currency, maximumFractionDigits: digits, minimumFractionDigits: digits }).format(Number(value) || 0);

export const compact = (value: number, currency = 'USD') =>
  new Intl.NumberFormat(undefined, { style: 'currency', currency, notation: 'compact', maximumFractionDigits: 1 }).format(Number(value) || 0);

export const monthLabel = (value: string, long = false) =>
  new Date(`${value.slice(0, 7)}-01T00:00:00`).toLocaleDateString(undefined, { month: long ? 'long' : 'short', year: '2-digit' });

export const monthRangeLabel = (start: string, months: number) => {
  const [y, m] = start.slice(0, 7).split('-').map(Number);
  const end = new Date(y, m - 1 + months - 1, 1);
  const endIso = `${end.getFullYear()}-${String(end.getMonth() + 1).padStart(2, '0')}-01`;
  return `${monthLabel(start)} to ${monthLabel(endIso)}`;
};

export const thisMonth = () => {
  const now = new Date();
  return `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-01`;
};

export const pct = (value: number | null | undefined, digits = 1) =>
  value === null || value === undefined || !Number.isFinite(Number(value)) ? '-' : `${Number(value) > 0 ? '+' : ''}${Number(value).toFixed(digits)}%`;

// What a driver works out to, in a plain sentence
export const driverLine = (d: Driver, currency: string) => {
  const g = (v: number) => (Number(v) ? `, ${Number(v) > 0 ? 'up' : 'down'} ${Math.abs(Number(v))}% a month` : '');
  if (d.kind === 'volume_price') return `${Number(d.volume)} a month${g(d.volume_growth)} at ${money(d.price, currency, 2)}${g(d.price_growth)}`;
  if (d.kind === 'fixed') return `${money(d.amount, currency)} a month${g(d.amount_growth)}`;
  if (d.kind === 'percent_of_revenue') return `${Number(d.percent)}% of planned sales each month`;
  return `Yearly pay of each person in the headcount plan, divided by 12${Number(d.on_cost) ? `, plus ${Number(d.on_cost)}% employer costs` : ''}`;
};
