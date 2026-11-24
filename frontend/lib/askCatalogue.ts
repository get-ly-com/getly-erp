// "Ask your business": the fixed catalogue of questions, shared by the API route and the page.
// Every question is a database function with checked parameters (planning.ask). A model may only
// pick one of these and fill its parameters; it never writes SQL. Without a model, simple
// keyword rules below pick the question instead, so the box still works.

export type QuestionKey =
  | 'revenue_by_period' | 'profit_by_month' | 'top_customers' | 'sales_by_product' | 'expenses_by_account'
  | 'overdue_invoices' | 'bills_due' | 'cash_runway' | 'stock_to_reorder' | 'payroll_cost' | 'pipeline_by_stage' | 'plan_vs_actual';

export type Params = { from?: string; to?: string; group?: 'month' | 'quarter'; limit?: number; min_days?: number; days?: number };

type Question = { key: QuestionKey; title: string; description: string; params: (keyof Params)[] };

export const QUESTIONS: Question[] = [
  { key: 'revenue_by_period', title: 'Sales by month or quarter', description: 'Total sales (revenue in the ledger) per month or per quarter between two dates.', params: ['from', 'to', 'group'] },
  { key: 'profit_by_month', title: 'Sales, costs and profit by month', description: 'Revenue, expenses and profit per month between two dates.', params: ['from', 'to'] },
  { key: 'top_customers', title: 'Top customers by sales', description: 'Customers ranked by invoiced sales between two dates, with what each still owes.', params: ['from', 'to', 'limit'] },
  { key: 'sales_by_product', title: 'Best-selling products and services', description: 'Products and services ranked by sales on invoices between two dates.', params: ['from', 'to', 'limit'] },
  { key: 'expenses_by_account', title: 'Where the money went', description: 'Spending by expense account between two dates, largest first.', params: ['from', 'to', 'limit'] },
  { key: 'overdue_invoices', title: 'Overdue invoices', description: 'Open invoices past their due date, optionally only those at least min_days late.', params: ['min_days'] },
  { key: 'bills_due', title: 'Bills to pay soon', description: 'Open bills due within the next N days, including overdue ones.', params: ['days'] },
  { key: 'cash_runway', title: 'Cash and runway', description: 'Cash in the bank now and how many months it lasts at the average costs of the last three closed months.', params: [] },
  { key: 'stock_to_reorder', title: 'Stock to reorder', description: 'Items at or below their reorder level, with how many to order and the cost.', params: [] },
  { key: 'payroll_cost', title: 'Payroll cost by month', description: 'Pay and employer costs per month between two dates. Only for people who run payroll.', params: ['from', 'to'] },
  { key: 'pipeline_by_stage', title: 'Sales pipeline by stage', description: 'Open CRM deals by stage with value and weighted value.', params: [] },
  { key: 'plan_vs_actual', title: 'Actual against plan', description: 'The latest approved plan against the ledger by account, between two dates.', params: ['from', 'to'] }
];

export const SUGGESTIONS = [
  'Who are our top customers this year?',
  'How long will our cash last?',
  'Which invoices are overdue?',
  'What should we reorder?',
  'How are we doing against the budget?',
  'Sales by quarter this year'
];

const PARAM_SCHEMA: Record<keyof Params, Record<string, unknown>> = {
  from: { type: 'string', description: 'First day, YYYY-MM-DD' },
  to: { type: 'string', description: 'Last day, YYYY-MM-DD' },
  group: { type: 'string', enum: ['month', 'quarter'] },
  limit: { type: 'integer', description: 'How many rows, 1 to 25' },
  min_days: { type: 'integer', description: 'Only invoices at least this many days late' },
  days: { type: 'integer', description: 'Bills due within this many days, 0 to 365' }
};

// One tool per question, for the Messages API
export const tools = () => QUESTIONS.map((q) => ({
  name: q.key,
  description: `${q.title}. ${q.description}`,
  input_schema: {
    type: 'object',
    properties: Object.fromEntries(q.params.map((k) => [k, PARAM_SCHEMA[k]])),
    required: [],
    additionalProperties: false
  }
}));

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const clampInt = (v: unknown, lo: number, hi: number) => {
  const n = Math.round(Number(v));
  return Number.isFinite(n) ? Math.min(hi, Math.max(lo, n)) : undefined;
};

// Whatever comes in (from a model or a person), only known keys of the right shape go on
export function cleanParams(key: QuestionKey, raw: any): Params {
  const q = QUESTIONS.find((x) => x.key === key);
  const out: Params = {};
  if (!q || !raw || typeof raw !== 'object') return out;
  for (const k of q.params) {
    const v = raw[k];
    if (v === undefined || v === null || v === '') continue;
    if ((k === 'from' || k === 'to') && typeof v === 'string' && DATE.test(v)) out[k] = v;
    if (k === 'group' && (v === 'month' || v === 'quarter')) out.group = v;
    if (k === 'limit') out.limit = clampInt(v, 1, 25);
    if (k === 'min_days') out.min_days = clampInt(v, 1, 3650);
    if (k === 'days') out.days = clampInt(v, 0, 365);
  }
  return out;
}

export const isQuestion = (key: string): key is QuestionKey => QUESTIONS.some((q) => q.key === key);

// ---------------------------------------------------------------- without a model
const iso = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;

// "this year", "last month", "last 6 months", "Q3", "2025" and the like
export function datesIn(text: string, todayIso: string): Pick<Params, 'from' | 'to'> {
  const t = text.toLowerCase();
  const today = new Date(`${todayIso}T00:00:00`);
  const y = today.getFullYear();
  const m = today.getMonth();
  const lastN = t.match(/(?:last|past)\s+(\d{1,2})\s+months?/);
  if (lastN) return { from: iso(new Date(y, m - Number(lastN[1]), 1)), to: iso(new Date(y, m, 0)) };
  if (/last month/.test(t)) return { from: iso(new Date(y, m - 1, 1)), to: iso(new Date(y, m, 0)) };
  if (/this month/.test(t)) return { from: iso(new Date(y, m, 1)), to: todayIso };
  if (/last year/.test(t)) return { from: `${y - 1}-01-01`, to: `${y - 1}-12-31` };
  if (/this year|year to date|ytd/.test(t)) return { from: `${y}-01-01`, to: todayIso };
  const q = t.match(/\bq([1-4])\b(?:\s*(\d{4}))?/);
  if (q) {
    const year = q[2] ? Number(q[2]) : y;
    const start = (Number(q[1]) - 1) * 3;
    return { from: iso(new Date(year, start, 1)), to: iso(new Date(year, start + 3, 0)) };
  }
  if (/this quarter/.test(t)) { const s = m - (m % 3); return { from: iso(new Date(y, s, 1)), to: todayIso }; }
  if (/last quarter/.test(t)) { const s = m - (m % 3) - 3; return { from: iso(new Date(y, s, 1)), to: iso(new Date(y, s + 3, 0)) }; }
  const year = t.match(/\b(20\d{2})\b/);
  if (year) return { from: `${year[1]}-01-01`, to: `${year[1]}-12-31` };
  return {};
}

const RULES: { key: QuestionKey; test: RegExp }[] = [
  { key: 'plan_vs_actual', test: /budget|plan|variance|on track|against (the )?(plan|budget)/ },
  { key: 'payroll_cost', test: /payroll|salar|wage|pay(ing)? (staff|people|employees)|staff cost/ },
  { key: 'cash_runway', test: /cash|runway|bank balance|how long .*last|money in the bank|burn/ },
  { key: 'overdue_invoices', test: /overdue|late (invoice|payment)|owe(s)? us|who owes|unpaid invoice|chase/ },
  { key: 'bills_due', test: /bills?|pay (soon|this week|next)|suppliers? (to pay|owed)|we owe/ },
  { key: 'stock_to_reorder', test: /reorder|stock|inventory|running (out|low)|order more/ },
  { key: 'pipeline_by_stage', test: /pipeline|deals?|opportunit|forecast(ed)? sales/ },
  { key: 'top_customers', test: /customer|client|who (buys|bought|spends)/ },
  { key: 'sales_by_product', test: /product|item|service|sell(s|ing)? (best|most)|best.?sell/ },
  { key: 'expenses_by_account', test: /spend|spent|expense|cost(s)? (by|breakdown)|where .*money (go|went)/ },
  { key: 'profit_by_month', test: /profit|margin|loss|costs? and/ },
  { key: 'revenue_by_period', test: /sales|revenue|turnover|income|sell|sold|earn/ }
];

export function route(text: string, todayIso: string): { key: QuestionKey; params: Params } | null {
  const t = text.toLowerCase();
  const rule = RULES.find((r) => r.test.test(t));
  if (!rule) return null;
  const params: Params = { ...datesIn(t, todayIso) };
  if (rule.key === 'revenue_by_period' && /quarter/.test(t)) params.group = 'quarter';
  const top = t.match(/top\s+(\d{1,2})/);
  if (top) params.limit = Number(top[1]);
  const days = t.match(/(\d{1,3})\s+days?/);
  if (days && rule.key === 'bills_due') params.days = Number(days[1]);
  if (days && rule.key === 'overdue_invoices') params.min_days = Number(days[1]);
  if (/this week/.test(t) && rule.key === 'bills_due') params.days = 7;
  return { key: rule.key, params: cleanParams(rule.key, params) };
}

// ---------------------------------------------------------------- answers without a model
export type Result = {
  question: QuestionKey; title: string; params: { from: string; to: string; limit: number };
  base: string; columns: { key: string; label: string; kind?: string }[]; rows: Record<string, any>[];
  summary: Record<string, any> | null; source: string; link: string;
};

const fmt = (v: any, currency: string) => new Intl.NumberFormat('en-US', { style: 'currency', currency, maximumFractionDigits: 0 }).format(Number(v) || 0);
const day = (v: string) => new Date(`${v.slice(0, 10)}T00:00:00`).toLocaleDateString('en-US', { day: 'numeric', month: 'short', year: 'numeric' });

export function plainAnswer(r: Result): string {
  const c = r.base;
  const s = r.summary || {};
  const span = r.params?.from ? `from ${day(r.params.from)} to ${day(r.params.to)}` : '';
  const first = r.rows[0];
  switch (r.question) {
    case 'revenue_by_period':
      return r.rows.length ? `Sales ${span} came to ${fmt(s.total, c)} over ${s.periods} ${s.periods === 1 ? 'period' : 'periods'}. The best was ${r.rows.reduce((a, b) => (Number(b.revenue) > Number(a.revenue) ? b : a)).period}.` : `No sales were recorded ${span}.`;
    case 'profit_by_month':
      return r.rows.length ? `${span[0]?.toUpperCase()}${span.slice(1)}, sales were ${fmt(s.revenue, c)} and costs ${fmt(s.costs, c)}, so ${Number(s.profit) >= 0 ? 'a profit' : 'a loss'} of ${fmt(Math.abs(s.profit), c)}.` : `Nothing was recorded ${span}.`;
    case 'top_customers':
      return first ? `Your biggest customer ${span} was ${first.customer} with ${fmt(first.sales, c)}. The ${r.rows.length} shown add up to ${fmt(s.total, c)}.` : `No invoiced sales ${span}.`;
    case 'sales_by_product':
      return first ? `${first.product} sold the most ${span}: ${fmt(first.sales, c)}.` : `No invoice lines ${span}.`;
    case 'expenses_by_account':
      return first ? `You spent ${fmt(s.total, c)} ${span}. The largest was ${first.account} at ${fmt(first.amount, c)}.` : `No costs were recorded ${span}.`;
    case 'overdue_invoices':
      return Number(s.invoices) ? `${s.invoices} ${Number(s.invoices) === 1 ? 'invoice is' : 'invoices are'} overdue, ${fmt(s.total, c)} in all. The oldest is ${first.number} from ${first.customer}, ${first.days_late} days late.` : 'Nothing is overdue. Everyone has paid on time.';
    case 'bills_due':
      return Number(s.bills) ? `${s.bills} ${Number(s.bills) === 1 ? 'bill comes' : 'bills come'} to ${fmt(s.total, c)}. The first is ${first.number} to ${first.vendor}, due ${day(first.due_date)}.` : 'No bills are due in that time.';
    case 'cash_runway':
      return s.runway_months !== null && s.runway_months !== undefined
        ? `You have ${fmt(s.cash, c)} in cash. At the last three months’ average costs of ${fmt(s.monthly_costs, c)} a month, that lasts about ${s.runway_months} months before any money comes in.`
        : `You have ${fmt(s.cash, c)} in cash. There are no costs in the last three closed months to work out a runway from.`;
    case 'stock_to_reorder':
      return Number(s.items) ? `${s.items} ${Number(s.items) === 1 ? 'item is' : 'items are'} at or below the reorder level. Topping up costs about ${fmt(s.total, c)}.` : 'Nothing needs reordering right now.';
    case 'payroll_cost':
      return r.rows.length ? `Payroll ${span} cost ${fmt(s.total, c)}.` : `No pay was posted to the ledger ${span}. If pay runs are approved in HR, they may not be paid and posted yet.`;
    case 'pipeline_by_stage':
      return Number(s.deals) ? `There are ${s.deals} open deals worth ${fmt(s.value, c)}, or ${fmt(s.weighted, c)} weighted by each stage’s chance of winning.` : 'There are no open deals.';
    case 'plan_vs_actual': {
      const rev = Number(s.revenue_actual) - Number(s.revenue_plan);
      const cost = Number(s.costs_actual) - Number(s.costs_plan);
      return `Against ${r.title.replace('Actual against plan: ', '')}, sales are ${fmt(Math.abs(rev), c)} ${rev >= 0 ? 'above' : 'below'} plan and costs are ${fmt(Math.abs(cost), c)} ${cost <= 0 ? 'under' : 'over'} plan.`;
    }
    default:
      return r.title;
  }
}
