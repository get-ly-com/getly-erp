import { rpc } from './db';

// Rule-based explanations for every module (migrations 940-942). No AI: the database judges each number
// against target lines for the company's industry, says what changed, and adds country tax, payroll and
// holiday checks. core.explain_module / core.explain_measure check membership themselves.

export type ExplainStatus = 'act' | 'watch' | 'good' | 'info' | 'empty';
export type ExplainItem = {
  measure: string; label: string; unit: string; period: string | null;
  value: number | null; display: string; status: ExplainStatus;
  target: { good: number; act: number; basis: string; sector: string | null } | null;
  headline: string; why: string[]; next: string[]; industry_kpi: boolean;
};
export type ExplainCheck = { topic: string; severity: 'act' | 'watch' | 'info'; text: string };
export type ExplainOverdue = { label: string; table: string; count: number; oldest: string; text: string };
export type ModuleExplain = {
  module: string; name: string; summary: string; rules: string;
  context: { industry: string | null; pack: string | null; sector: string | null; trade: string | null;
    country: string | null; country_name: string | null; country_status: string | null; currency: string | null };
  items: ExplainItem[]; country_checks: ExplainCheck[]; overdue: ExplainOverdue[];
  notes: { severity: string; text: string }[];
};

// Screens that live inside another product's pages but have their own explanations
const ALIASES: [string, string][] = [
  ['/dashboard/analytics/ceo', 'ceo'],
  ['/dashboard/analytics/forecast', 'forecasting'],
  ['/dashboard/analytics/plans', 'scenarios'],
  ['/dashboard/inventory/requests', 'procurement'],
  ['/dashboard/inventory/replenishment', 'supply_chain'],
  ['/dashboard/docs/contracts', 'contracts'],
  ['/dashboard/accounting/taxes', 'tax'],
  ['/dashboard/accounting/planning', 'planning'],
  ['/dashboard/hr/learning', 'learning'],
  ['/dashboard/shop/products', 'ecommerce'],
  ['/dashboard/shop/register', 'pos'],
  ['/dashboard/partners/sellers', 'marketplace'],
  ['/dashboard/governance/carbon', 'sustainability'],
  ['/dashboard/governance/audits', 'audit'],
  ['/dashboard/governance/compliance', 'compliance'],
  ['/dashboard/video', 'meetings'],
  ['/dashboard/api', 'developer_api']
];

const MODULES = new Set([
  'assistant', 'brain', 'crm', 'discovery', 'chat', 'social', 'accounting', 'finance', 'inventory', 'projects', 'docs', 'field',
  'school', 'subscriptions', 'discuss', 'workforce', 'iot', 'manufacturing', 'hr', 'scheduler', 'meetings', 'analytics',
  'integrations', 'developer_api', 'import', 'shop', 'marketing', 'partners', 'revenue', 'spend', 'compensation', 'travel',
  'governance', 'mobile', 'countries', 'industries', 'setup', 'access', 'security', 'morning', 'team', 'procurement',
  'supply_chain', 'ceo', 'forecasting', 'contracts', 'tax', 'partners_portal', 'learning', 'ecommerce', 'pos', 'marketplace',
  'sustainability', 'audit', 'planning', 'compliance', 'scenarios'
]);

// Which module's explanations belong to this screen (null on Today and pages outside a module)
export const explainModuleFor = (pathname: string, productKey?: string): string | null => {
  const alias = ALIASES.find(([path]) => pathname === path || pathname.startsWith(`${path}/`));
  if (alias) return alias[1];
  if (productKey && MODULES.has(productKey)) return productKey;
  const first = /^\/dashboard\/([a-z_-]+)/.exec(pathname)?.[1]?.replace(/-/g, '_');
  return first && MODULES.has(first) ? first : null;
};

export const explainModule = (module: string) => rpc<ModuleExplain>('core', 'explain_module', { p_module: module });
export const explainMeasure = (measure: string) => rpc<ExplainItem>('core', 'explain_measure', { p_measure: measure });

export const STATUS_TEXT: Record<ExplainStatus, { text: string; cls: string }> = {
  act: { text: 'Act on it', cls: 'overdue' },
  watch: { text: 'Watch', cls: 'pending' },
  good: { text: 'On target', cls: 'done' },
  info: { text: 'For reference', cls: 'info' },
  empty: { text: 'No records yet', cls: '' }
};
