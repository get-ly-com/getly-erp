import { rpc } from './db';
import type { Env } from './platformAdmin';

// What each company really earns ErpJoy, how much file space it may use, and copying one company's setup into another.
// Platform admins with two-step sign-in only; the database refuses everyone else. Amounts are US dollars.
const admin = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params, false);

export type UnitCost = 'email' | 'sms' | 'whatsapp' | 'storage_gb';
export type CompanyProfit = {
  id: string; name: string; plan: string; revenue: number; ai_cost: number;
  emails: number; texts: number; whatsapps: number; messages_cost: number | null;
  bytes: number; space_limit: number; storage_cost: number | null;
  actions: number; shared_cost: number | null; profit: number | null;
};
export type ProfitReport = { days: number; environment: Env; rates: Partial<Record<UnitCost, number>>; shared_month: string | null; companies: CompanyProfit[] };

export type SpacePlans = { plans: { plan: string; gb: number }[]; companies: { id: string; name: string; gb: number; reason: string; set_at: string }[] };

export type SetupPart = 'accounts' | 'cost_centers' | 'payment_terms' | 'tax_rates' | 'departments' | 'roles' | 'items' | 'services' | 'email_templates' | 'price_book';
export type PartCounts = Partial<Record<SetupPart, number>>;
export type SetupPreview = { allowed: boolean; asks_owner: boolean; source: PartCounts; target: PartCounts; source_currency: string | null; target_currency: string | null };
export type SetupCopy = { id: string; source: string; target: string; parts: SetupPart[]; status: 'waiting' | 'done' | 'refused' | 'cancelled'; copied: PartCounts; created_at: string; decided_at: string | null };
export type SetupOffer = { id: string; note: string; created_at: string; parts: PartCounts };

export const companiesApi = {
  profit: (env: Env) => admin<ProfitReport>('platform_company_profit', { p_env: env }),
  saveUnitCost: (kind: UnitCost, usd: number | null) => admin('platform_unit_cost_save', { p_kind: kind, p_usd: usd }),
  space: () => admin<SpacePlans>('platform_storage_plans'),
  savePlanSpace: (plan: string, gb: number) => admin('platform_storage_plan_save', { p_plan: plan, p_gb: gb }),
  saveCompanySpace: (tenant: string, gb: number | null, reason: string) => admin('platform_storage_company_save', { p_tenant: tenant, p_gb: gb, p_reason: reason }),
  preview: (source: string, target: string) => admin<SetupPreview>('platform_setup_preview', { p_source: source, p_target: target }),
  copy: (source: string, target: string, parts: SetupPart[], note: string) =>
    admin<{ id: string; status: 'waiting' | 'done'; copied: PartCounts | null }>('platform_setup_copy', { p_source: source, p_target: target, p_parts: parts, p_note: note }),
  copies: () => admin<SetupCopy[]>('platform_setup_copies'),
  cancelCopy: (id: string) => admin('platform_setup_cancel', { p_id: id }),
  // The company's own side
  offers: () => rpc<SetupOffer[]>('core', 'setup_offers'),
  decide: (id: string, accept: boolean) => rpc<{ copied: PartCounts | null }>('core', 'setup_offer_decide', { p_id: id, p_accept: accept })
};

export const UNIT_COSTS: { key: UnitCost; label: string; each: string }[] = [
  { key: 'email', label: 'One email', each: 'per email' },
  { key: 'sms', label: 'One text message', each: 'per text message part' },
  { key: 'whatsapp', label: 'One WhatsApp message', each: 'per WhatsApp message' },
  { key: 'storage_gb', label: 'File space', each: 'per GB each month' }
];

export const SETUP_PARTS: { key: SetupPart; label: string }[] = [
  { key: 'accounts', label: 'Chart of accounts' }, { key: 'cost_centers', label: 'Cost centres' }, { key: 'payment_terms', label: 'Payment terms' },
  { key: 'tax_rates', label: 'Tax rates' }, { key: 'departments', label: 'Departments' }, { key: 'roles', label: 'Roles and what they may do' },
  { key: 'items', label: 'Items, with no stock' }, { key: 'services', label: 'Bookable services' }, { key: 'email_templates', label: 'Email templates' },
  { key: 'price_book', label: 'Price book' }
];

// What has to be entered before every company's profit can be worked out
export function missingCosts(r: ProfitReport): string[] {
  const sent = (key: 'emails' | 'texts' | 'whatsapps') => r.companies.some((c) => c[key] > 0);
  return [
    ...(sent('emails') && r.rates.email == null ? ['the cost of one email'] : []),
    ...(sent('texts') && r.rates.sms == null ? ['the cost of one text message'] : []),
    ...(sent('whatsapps') && r.rates.whatsapp == null ? ['the cost of one WhatsApp message'] : []),
    ...(r.companies.some((c) => c.bytes > 0) && r.rates.storage_gb == null ? ['the cost of 1 GB of file space'] : []),
    ...(r.shared_month == null ? ['one month of hosting costs, under Our costs'] : [])
  ];
}

export type ProfitSort = 'loss' | 'revenue' | 'name';
export function sortCompanies(rows: CompanyProfit[], by: ProfitSort): CompanyProfit[] {
  const order: Record<ProfitSort, (a: CompanyProfit, b: CompanyProfit) => number> = {
    loss: (a, b) => (a.profit ?? Infinity) - (b.profit ?? Infinity) || a.name.localeCompare(b.name),
    revenue: (a, b) => b.revenue - a.revenue || a.name.localeCompare(b.name),
    name: (a, b) => a.name.localeCompare(b.name)
  };
  return [...rows].sort(order[by]);
}

export function sizeText(bytes: number): string {
  if (bytes >= 1024 ** 3) return `${Math.round((bytes / 1024 ** 3) * 100) / 100} GB`;
  if (bytes >= 1024 ** 2) return `${Math.round((bytes / 1024 ** 2) * 10) / 10} MB`;
  return bytes > 0 ? `${Math.max(1, Math.round(bytes / 1024))} KB` : '0';
}

// The same limits the database checks
export const spaceProblem = (gb: string): string | null =>
  !gb.trim() || !(Number(gb) > 0) || Number(gb) > 10000 ? 'Enter a size from 0.1 to 10,000 GB.' : null;
export const unitCostProblem = (usd: string): string | null =>
  usd.trim() && !(Number(usd) >= 0 && Number(usd) < 1000) ? 'Enter an amount from 0 to 999, or leave it blank.' : null;

// "12 items, with no stock · 3 tax rates"
export function countsText(counts: PartCounts): string {
  const said = SETUP_PARTS.filter((p) => counts[p.key]).map((p) => `${counts[p.key]} ${p.label.charAt(0).toLowerCase()}${p.label.slice(1)}`);
  return said.length ? said.join(' · ') : 'nothing new';
}
