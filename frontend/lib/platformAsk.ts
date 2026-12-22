import { rpc } from './db';
import type { Env } from './platformAdmin';
import { getSupabase } from './supabase';

// Ask: a fixed list of questions about ErpJoy itself, each answered by one read-only database function. This file has
// the shapes, the word rules that pick a question and its details (no AI), the form a model fills when the rules find
// nothing (it only picks a question from the list, never writes SQL), and the formatting. Platform admins only.

export type NumberKind = 'actual' | 'forecast' | 'simulated' | 'estimate';
export type Area = 'money' | 'customers' | 'growth' | 'world' | 'product' | 'agents' | 'risk' | 'build';
export type PickedBy = 'rules' | 'ai' | 'you';
export type GapReason = 'no_match' | 'ai_declined' | 'missing_parameter';

export type ParamSpec =
  | { type: 'env'; default?: string }
  | { type: 'country'; default?: string }
  | { type: 'int'; min?: number; max?: number; default?: number }
  | { type: 'enum'; values: string[]; default?: string };

export type AskEntry = {
  id: string; area: Area; label: string; description: string; examples: string[];
  params: Record<string, ParamSpec>; kind: NumberKind;
};
export type AskCatalog = {
  today: string; ai_feature: string; home_tenant: string | null; entries: AskEntry[];
  recent: { at: string; question: string | null; catalog_id: string | null; answered: boolean; confidence: string | null }[];
};

export type AskNumber = {
  key: string; label: string; value: number | null; unit: string; kind: NumberKind;
  small?: boolean; counts?: { num: number; den: number; accounts: number };
};
export type AskEvidence = { label: string; source: string; link: string | null; rows: Record<string, unknown>[] };
export type AskOption = { label: string; link: string; gate: 'screen' | 'approvals' | 'simulation' };
export type Confidence = { level: 'none' | 'low' | 'medium' | 'high'; n: number; basis: string };
export type AskAnswer = {
  id: string; title: string; kind: NumberKind; sentence: string; numbers: AskNumber[]; evidence: AskEvidence[];
  confidence: Confidence; options: AskOption[]; params: Record<string, unknown>; as_of: string;
  catalog_id: string; label: string; area: Area; picked_by: PickedBy;
};
export type AskGap = {
  question: string; reason: GapReason; asks: number; first_at: string; last_at: string;
  register_status: string | null; register_id: string | null;
};
export type GapResult = { logged: boolean; asks: number; register: string; answer: string };

export type Params = Record<string, string | number>;
export type Match = { id: string; params: Params; missing: string[] };

export const AREA_LABEL: Record<Area, string> = {
  money: 'Money', customers: 'Customers', growth: 'Growth', world: 'World', product: 'Product',
  agents: 'AI agents', risk: 'Risk and security', build: 'Build'
};
export const KIND_LABEL: Record<NumberKind, string> = { actual: 'Actual', forecast: 'Forecast', simulated: 'Simulated', estimate: 'Estimate' };
export const CONFIDENCE_LABEL: Record<Confidence['level'], string> = {
  none: 'No answer possible yet', low: 'Not very sure', medium: 'Fairly sure', high: 'Sure'
};
export const PICKED_LABEL: Record<PickedBy, string> = { rules: 'Matched by your words', ai: 'Question picked by AI', you: 'Chosen by you' };
export const MAX_QUESTION = 500;

// Answers from the database point at screens of an older admin page. Each is mapped to the page that shows the same
// thing here, or to null when there is no such page, and then no link is shown.
const PAGES: Record<string, string> = {
  'money/founder': '/dashboard/platform/money?tab=summary',
  'money/contracts': '/dashboard/platform/money?tab=contracts',
  'money/subscriptions': '/dashboard/platform/money?tab=changes',
  'money/unit_economics': '/dashboard/platform/money?tab=customer-costs',
  'customers/health': '/dashboard/platform/health',
  'customers/companies': '/dashboard/platform?tab=companies',
  'today/approvals': '/dashboard/platform/approvals',
  'risk/status': '/dashboard/platform?tab=status',
  'risk/audit': '/dashboard/platform?tab=audit',
  'risk/guard': '/dashboard/platform?tab=guard',
  'product/help': '/dashboard/platform?tab=help'
};
const OLD_LINK = /^\/dashboard\/platform#([a-z0-9_]+\/[a-z0-9_]+)$/;

export function pageLink(link: string | null | undefined): string | null {
  const key = OLD_LINK.exec(link || '')?.[1];
  return key && Object.prototype.hasOwnProperty.call(PAGES, key) ? PAGES[key] : null;
}

// ---------------------------------------------------------------- countries
// Names people type. Two-letter codes typed in capitals ("AE", "GB") are read too; the database checks every code.
const COUNTRY_NAMES: [RegExp, string][] = [
  [/\b(united arab emirates|the uae|uae|emirates|dubai|abu dhabi|sharjah)\b/, 'AE'],
  [/\b(saudi arabia|saudi|ksa|riyadh|jeddah)\b/, 'SA'],
  [/\b(qatar|doha)\b/, 'QA'], [/\b(kuwait)\b/, 'KW'], [/\b(bahrain)\b/, 'BH'], [/\b(oman|muscat)\b/, 'OM'],
  [/\b(egypt|cairo)\b/, 'EG'], [/\b(jordan)\b/, 'JO'], [/\b(lebanon)\b/, 'LB'], [/\b(iraq)\b/, 'IQ'], [/\b(morocco)\b/, 'MA'],
  [/\b(turkey|turkiye)\b/, 'TR'], [/\b(pakistan|karachi|lahore)\b/, 'PK'], [/\b(india|mumbai|delhi)\b/, 'IN'], [/\b(bangladesh)\b/, 'BD'],
  [/\b(united kingdom|the uk|uk|britain|great britain|england|london)\b/, 'GB'], [/\b(ireland)\b/, 'IE'],
  [/\b(united states|the us|usa|america)\b/, 'US'], [/\b(canada)\b/, 'CA'], [/\b(mexico)\b/, 'MX'], [/\b(brazil)\b/, 'BR'],
  [/\b(germany)\b/, 'DE'], [/\b(france)\b/, 'FR'], [/\b(spain)\b/, 'ES'], [/\b(italy)\b/, 'IT'], [/\b(netherlands|holland)\b/, 'NL'],
  [/\b(belgium)\b/, 'BE'], [/\b(poland)\b/, 'PL'], [/\b(sweden)\b/, 'SE'], [/\b(switzerland)\b/, 'CH'], [/\b(portugal)\b/, 'PT'],
  [/\b(nigeria|lagos)\b/, 'NG'], [/\b(kenya|nairobi)\b/, 'KE'], [/\b(south africa)\b/, 'ZA'], [/\b(ghana)\b/, 'GH'],
  [/\b(singapore)\b/, 'SG'], [/\b(malaysia)\b/, 'MY'], [/\b(indonesia)\b/, 'ID'], [/\b(philippines)\b/, 'PH'], [/\b(vietnam)\b/, 'VN'],
  [/\b(thailand)\b/, 'TH'], [/\b(hong kong)\b/, 'HK'], [/\b(china)\b/, 'CN'], [/\b(japan)\b/, 'JP'], [/\b(south korea|korea)\b/, 'KR'],
  [/\b(australia)\b/, 'AU'], [/\b(new zealand)\b/, 'NZ']
];
// Capitals that are words or abbreviations in questions, not countries
const NOT_COUNTRIES = new Set(['AI', 'OK', 'AM', 'PM', 'IS', 'IT', 'TV', 'HR', 'PR', 'QA', 'CA', 'MY', 'NO', 'DO', 'BE', 'ID', 'IN', 'TO', 'SO', 'AT', 'ME', 'BY', 'ON', 'OR', 'AN', 'AS', 'GO', 'UP']);

export function countryIn(text: string): string | undefined {
  const t = text.toLowerCase();
  for (const [re, code] of COUNTRY_NAMES) if (re.test(t)) return code;
  const codes = text.match(/\b[A-Z]{2}\b/g) || [];
  return codes.find((c) => !NOT_COUNTRIES.has(c));
}

// ---------------------------------------------------------------- periods
const MONTH_DAYS = 30;
// How many days back a question looks ("last 90 days", "this year", "last quarter"); undefined = the entry's default
export function daysIn(text: string, todayIso: string): number | undefined {
  const t = text.toLowerCase();
  const today = new Date(`${todayIso}T00:00:00Z`);
  const sinceStart = (d: Date) => Math.max(1, Math.round((today.getTime() - d.getTime()) / 86400000) + 1);
  const n = t.match(/\b(?:last|past|previous)\s+(\d{1,3})\s+(day|week|month|year)s?\b/);
  if (n) return Number(n[1]) * ({ day: 1, week: 7, month: MONTH_DAYS, year: 365 } as Record<string, number>)[n[2]];
  if (/\btoday\b/.test(t)) return 1;
  if (/\bthis week\b/.test(t)) return ((today.getUTCDay() + 6) % 7) + 1;
  if (/\b(last|past) week\b/.test(t)) return 7;
  if (/\bthis month\b/.test(t)) return today.getUTCDate();
  if (/\b(last|past) month\b/.test(t)) return MONTH_DAYS;
  if (/\bthis quarter\b/.test(t)) return sinceStart(new Date(Date.UTC(today.getUTCFullYear(), Math.floor(today.getUTCMonth() / 3) * 3, 1)));
  if (/\b(last|past) quarter\b/.test(t)) return 90;
  if (/\b(this year|year to date|ytd)\b/.test(t)) return sinceStart(new Date(Date.UTC(today.getUTCFullYear(), 0, 1)));
  if (/\b(last|past) year\b|\b12 months\b/.test(t)) return 365;
  return undefined;
}

export function monthsIn(text: string, todayIso: string): number | undefined {
  const m = text.toLowerCase().match(/\b(?:last|past|previous)\s+(\d{1,2})\s+months?\b/);
  if (m) return Number(m[1]);
  const d = daysIn(text, todayIso);
  return d === undefined ? undefined : Math.max(1, Math.round(d / MONTH_DAYS));
}

export function envIn(text: string): Env | undefined {
  return /\b(test|testing|qa|demo|seeded)\s+(compan(y|ies)|data|env(ironment)?|mode|tenants?)\b|\bin test\b|\btest view\b/i.test(text) ? 'test' : undefined;
}

// Simulation levers in plain words: "hire 2 salespeople", "$5k a month on marketing", "raise prices by 10%", "500 agent leads a month"
const amount = (s: string) => { const k = /k$/i.test(s.trim()); const n = Number(s.replace(/[$,\sk]/gi, '')); return Number.isFinite(n) ? n * (k ? 1000 : 1) : undefined; };
export function leversIn(text: string): Params {
  const t = text.toLowerCase();
  const out: Params = {};
  const reps = t.match(/\b(?:hire|hiring|add|adding|with|plus)\s+(\d{1,2})\s+(?:more\s+)?(?:sales\s?(?:people|persons|reps?|staff)|salespeople|sellers|reps?)\b/);
  if (reps) out.sales_reps = Number(reps[1]);
  const mkt = t.match(/(\$?\s?[\d,.]+\s?k?)\s+(?:a|per|each)\s+month\s+(?:on|for|in)\s+(?:marketing|ads|advertising)/)
    || t.match(/(?:marketing|ads|advertising)\s+(?:budget|spend)?\s*(?:of|at|to)?\s*(\$\s?[\d,.]+\s?k?|[\d,.]+\s?k)\b/);
  if (mkt) { const v = amount(mkt[1]); if (v !== undefined) out.marketing_usd_month = Math.round(v); }
  const price = t.match(/\b(raise|increase|cut|lower|drop|reduce)\s+(?:the\s+|our\s+)?prices?\s+by\s+(\d{1,3})\s?%/);
  if (price) out.price_change_pct = Number(price[2]) * (/raise|increase/.test(price[1]) ? 1 : -1);
  const leads = t.match(/\b(\d{1,6})\s+(?:agent\s+)?leads\s+(?:a|per|each)\s+month\b/);
  if (leads) out.agent_leads_month = Number(leads[1]);
  return out;
}

// ---------------------------------------------------------------- rules (no AI)
// Order matters: the first rule whose words match, among the entries in the catalog, wins.
// needs: a parameter without which the rule does not apply (the question is about something else)
type Rule = { id: string; test: RegExp; needs?: 'country'; orIf?: (t: string, country?: string) => boolean };
const RULES: Rule[] = [
  { id: 'simulate_3y', test: /\b(simulat\w*|projection|project (our |the )?(mrr|revenue|growth)|forecast|what if|what happens if|next (3|three) years|36 months|in (3|three) years)\b/ },
  { id: 'agents_revenue', test: /\bagents?\b.*\b(revenue|money|deals?|won|win|earn\w*|generat\w*|sales|contracts?)\b|\b(revenue|deals?|contracts?)\b.*\b(from|by) (the |our |ai )?agents?\b/ },
  { id: 'agent_activity', test: /\bagents?\b.*\b(do|did|doing|done|activity|cost|costs|run|ran|runs|busy|work\w*)\b|\bagent activity\b/ },
  { id: 'pending_approvals', test: /\bapprov\w*|\bwaiting (for|on) me\b|\bneeds? my (decision|attention|ok|approval)\b|\bwhat needs me\b|\bpending\b|\bmy inbox\b/ },
  { id: 'customers_at_risk', test: /\bat risk\b|\bmight (churn|leave)\b|\b(likely|going|about) to (churn|leave)\b|\bunhealthy\b|\bhealth score\b|\bhealth of (our |my )?(customers|accounts)\b|\bchurn risk\b|\brisky (customers|accounts)\b/ },
  { id: 'where_lose_sales', test: /\b(lose|losing|lost) (sales|deals?)\b|\bdeals? (drop|fall)\w*\b|\bdrop.?off\b|\bwhere (do |are )?we (lose|losing)\b|\bwhy (do |did )?we (lose|lost)\b|\bfunnel\b/ },
  { id: 'renewals_due', test: /\brenew\w*|\bcontracts? (ending|expir\w*|up for)\b|\bexpir\w*/ },
  { id: 'churn', test: /\bchurn\w*|\blost (customers?|clients?)\b|\bcustomers? (did )?(we )?lose\b|\b(customers?|clients?) (we )?lost\b|\bcancell?ations?\b|\blose (customers|clients)\b/ },
  { id: 'unit_economics', test: /\b(cac|ltv|lifetime value|payback|unit economics|gross margin|acquisition cost|customer acquisition)\b/ },
  { id: 'ai_margin', test: /\bai\b.*\b(cost|costs|margin|spend|charge\w*|usage|calls?|bill)\b|\b(cost|margin|usage|spend) of ai\b/ },
  { id: 'country_readiness', test: /\b(ready|readiness|can we serve|do we support|prepared)\b/, needs: 'country' },
  { id: 'untapped_opportunities', test: /\buntapped\b|\bopportunit\w*|\b(which|what) (markets?|countries) should\b|\bnew (markets?|countries)\b|\bwhere (should|could|can) we (expand|enter|go)\b|\benter next\b/ },
  { id: 'growth_countries', test: /\b(grow\w*|fastest|expanding)\b.*\b(countr\w*|markets?|regions?)\b|\b(countr\w*|markets?|regions?)\b.*\b(grow\w*|fastest)\b|\bwhere (are |is )?(we|erpjoy) grow\w*/ },
  { id: 'industries_fastest', test: /\b(industr\w*|trades?|sectors?|verticals?)\b.*\b(buy\w*|fast\w*|grow\w*|most|top|best)\b|\b(buy\w*|fast\w*|top|best)\b.*\b(industr\w*|trades|sectors|verticals)\b/ },
  { id: 'revenue_by_country', test: /\b(revenue|mrr|earn\w*|income|money|sales)\b.*\b(by|per|each) countr\w*/, orIf: (t, c) => Boolean(c) && /\b(revenue|mrr|earn\w*|income|money|sales)\b/.test(t) },
  { id: 'mrr_movements', test: /\bmrr bridge\b|\bexpansion\b|\bcontraction\b|\bwhere (did |does )?(the )?(mrr|revenue) (come|came|go|went)\b|\bnew mrr\b|\breactivat\w*/ },
  { id: 'win_rate', test: /\bwin rate\b|\bclose rate\b|\bconversion rate\b|\bhow many (quotes|deals) (do |did )?we win\b|\bwin(ning)? (percentage|ratio)\b/ },
  { id: 'pipeline_value', test: /\bpipeline (value|worth)\b|\bopen quotes?\b|\bquotes? out\b|\btrials?\b|\bvalue of (the |our )?pipeline\b/ },
  { id: 'prospects', test: /\bprospects?\b|\bleads?\b|\bdiscovery (found|find)\b/ },
  { id: 'modules_retention', test: /\bretention\b|\bretain\w*|\bkeeps? customers\b|\bsticky\b|\bstickiness\b|\bmodules?\b.*\b(used|use|popular|most)\b|\bfeatures? (that )?keep\b/ },
  { id: 'unused_features', test: /\bunused\b|\bnobody uses?\b|\bno one uses?\b|\bnot used\b|\bdead features?\b|\bnever used\b/ },
  { id: 'help_gaps', test: /\bhelp (search\w*|articles?)\b|\bsearch\w* .*\bnot (find\w*|found)\b|\bcan'?t find\b|\bcannot find\b|\bproduct gaps?\b|\bmissing features?\b/ },
  { id: 'activation', test: /\bsign.?ups?\b|\bactivation\b|\bactivated\b|\bonboard\w* companies\b|\bnew companies\b/ },
  { id: 'cash_runway', test: /\brunway\b|\bcash\b|\bburn\w*|\bbank balance\b|\bhow long .*(money|cash) (last|lasts)\b/ },
  { id: 'security_signals', test: /\bsecurity\b|\bbreach\w*|\bdenied\b|\bbreak.?glass\b|\bhack\w*|\bintrusion\b|\bsuspicious\b/ },
  { id: 'system_status', test: /\bstatus\b|\buptime\b|\bincidents?\b|\boutages?\b|\bsystems? (up|down|ok)\b|\bis (anything|something|it) down\b|\ball systems\b/ },
  { id: 'open_gaps', test: /\bbugs?\b|\bengineering register\b|\bopen (gaps?|issues?|items?|risks?)\b|\b(gaps?|issues|bugs)\b.*\bopen\b|\btech(nical)? debt\b/ },
  { id: 'company_health', test: /\b(global |overall )?health of (my |the |our )?(company|business|erpjoy)\b|\bbig picture\b|\bhow are we doing\b|\bhow is (the |my |our )?(company|business) doing\b|\boverview\b|\bstate of (the |our )?(company|business)\b|\bhow healthy\b/ },
  { id: 'mrr_now', test: /\b(mrr|arr|recurring revenue|revenue|how much (do |did )?we (make|earn))\b/ }
];

// Picks a catalog entry and its parameters from the words alone. Only ids present in `entries` can be picked.
// Returns null when nothing matches; `missing` lists parameters the entry needs and the question did not give.
export function matchQuestion(question: string, entries: AskEntry[], todayIso: string): Match | null {
  const text = question.replace(/\s+/g, ' ').trim();
  if (text.length < 2) return null;
  const t = text.toLowerCase();
  const allowed = new Map(entries.map((e) => [e.id, e]));
  const country = countryIn(text);
  let lacking: Match | null = null;   // a rule that fits but needs a detail the question did not give
  for (const rule of RULES) {
    const entry = allowed.get(rule.id);
    if (!entry) continue;
    if (!rule.test.test(t) && !(rule.orIf && rule.orIf(t, country))) continue;
    if (rule.needs === 'country' && !country) {
      lacking = lacking || { id: entry.id, params: paramsFor(entry, text, todayIso, country), missing: ['country'] };
      continue;
    }
    return { id: entry.id, params: paramsFor(entry, text, todayIso, country), missing: [] };
  }
  return lacking;
}

// The parameters an entry declares, read from the question (the database fills defaults and checks every value)
export function paramsFor(entry: AskEntry, question: string, todayIso: string, country = countryIn(question)): Params {
  const spec = entry.params || {};
  const raw: Record<string, unknown> = {};
  if ('env' in spec) raw.env = envIn(question);
  if ('country' in spec) raw.country = country;
  if ('days' in spec) {
    const d = daysIn(question, todayIso);
    const s = spec.days;
    raw.days = d === undefined ? undefined : s.type === 'enum' ? (d <= 30 ? '30' : '90') : d;
  }
  if ('months' in spec) raw.months = monthsIn(question, todayIso);
  Object.assign(raw, Object.fromEntries(Object.entries(leversIn(question)).filter(([k]) => k in spec)));
  return validateParams(spec, raw).params;
}

// Only declared parameters of the right type go on; the rest are dropped (listed) or refused (errors).
export function validateParams(spec: Record<string, ParamSpec>, raw: unknown): { params: Params; dropped: string[]; errors: string[] } {
  const src = raw && typeof raw === 'object' && !Array.isArray(raw) ? (raw as Record<string, unknown>) : {};
  const params: Params = {};
  const errors: string[] = [];
  const dropped = Object.keys(src).filter((k) => !(k in (spec || {})) && src[k] !== undefined);
  for (const [k, s] of Object.entries(spec || {})) {
    const value = src[k];
    if (value === undefined || value === null || String(value).trim() === '') continue;
    const v = String(value).trim();
    if (s.type === 'env') {
      if (v === 'live' || v === 'test') params[k] = v; else errors.push('Choose live or test companies');
    } else if (s.type === 'country') {
      if (/^[A-Za-z]{2}$/.test(v)) params[k] = v.toUpperCase(); else errors.push(`Use a two-letter country code for ${k}, like AE`);
    } else if (s.type === 'int') {
      const n = Number(v);
      if (!Number.isFinite(n) || !/^-?\d{1,7}(\.\d+)?$/.test(v)) { errors.push(`Use a whole number for ${k}`); continue; }
      params[k] = Math.min(s.max ?? Infinity, Math.max(s.min ?? -Infinity, Math.round(n)));
    } else if (s.type === 'enum') {
      if (s.values.includes(v)) params[k] = v; else errors.push(`${k} must be one of: ${s.values.join(', ')}`);
    }
  }
  return { params, dropped, errors };
}

// The screen's live/test switch applies unless the question named the environment itself
export function withEnv(entry: AskEntry, params: Params, env: Env): Params {
  if (!('env' in (entry.params || {})) || params.env) return params;
  return { ...params, env };
}

// ---------------------------------------------------------------- the model's form (AI picker, opt-in)
const PARAM_SCHEMA: Record<string, Record<string, unknown>> = {
  env: { type: 'string', enum: ['live', 'test'], description: 'live (real customers) unless the question asks about test companies' },
  country: { type: 'string', description: 'Two-letter country code, like AE or GB' },
  days: { type: 'integer', description: 'How many days back from today' },
  months: { type: 'integer', description: 'How many months back, 1 to 13' },
  sales_reps: { type: 'integer', description: 'Salespeople to add in the simulation' },
  marketing_usd_month: { type: 'integer', description: 'Marketing spend a month in USD in the simulation' },
  price_change_pct: { type: 'integer', description: 'Price change in percent in the simulation, negative to cut' },
  agent_leads_month: { type: 'integer', description: 'Agent leads a month in the simulation' }
};

export function pickSchema(entries: AskEntry[]) {
  const used = new Set(entries.flatMap((e) => Object.keys(e.params || {})));
  const props = Object.fromEntries([...used].filter((k) => PARAM_SCHEMA[k]).map((k) => [k, PARAM_SCHEMA[k]]));
  return {
    type: 'object',
    properties: {
      id: { type: 'string', enum: [...entries.map((e) => e.id), 'none'] },
      params: { type: 'object', properties: props, additionalProperties: false }
    },
    required: ['id', 'params'],
    additionalProperties: false
  };
}

export function catalogForPrompt(entries: AskEntry[]): string {
  return entries.map((e) => `${e.id}: ${e.label}. ${e.description} Parameters: ${Object.keys(e.params || {}).join(', ') || 'none'}. Example: ${e.examples[0]}`).join('\n');
}

// The model's reply, read strictly: an id from the catalog (not "none") and checked parameters, or null
export function readPick(text: string, entries: AskEntry[]): { id: string; params: Params; errors: string[] } | null {
  let parsed: any;
  try { parsed = JSON.parse(text); } catch { return null; }
  const entry = entries.find((e) => e.id === parsed?.id);
  if (!entry) return null;
  const { params, errors } = validateParams(entry.params, parsed?.params);
  return { id: entry.id, params, errors };
}

// ---------------------------------------------------------------- formatting
const usdFmt = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD', maximumFractionDigits: 0 });
const usdCents = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD', minimumFractionDigits: 2, maximumFractionDigits: 2 });

// A number as it is shown: a ratio under the small-number rule shows its counts ("1 of 2"); no value says why
export function formatNumber(n: AskNumber): string {
  if (n.unit === '%' && (n.value === null || n.small) && n.counts) {
    return n.counts.den > 0 ? `${fmt(n.counts.num)} of ${fmt(n.counts.den)}` : '0 of 0';
  }
  if (n.value === null || n.value === undefined) return 'Not enough data';
  if (n.unit === 'USD') return Math.abs(n.value) < 100 && n.value % 1 !== 0 ? usdCents.format(n.value) : usdFmt.format(n.value);
  if (n.unit === '%') return `${fmt(n.value)}%`;
  if (n.unit === 'of 100') return `${fmt(n.value)} / 100`;
  if (n.unit === 'months') return `${fmt(n.value)} months`;
  return fmt(n.value);
}
const fmt = (v: number) => Number(v).toLocaleString('en-US', { maximumFractionDigits: 1 });

// Evidence rows as a small table: the columns are the keys of the first rows, in plain words
export function evidenceColumns(rows: Record<string, unknown>[]): string[] {
  const keys: string[] = [];
  for (const r of rows.slice(0, 20)) for (const k of Object.keys(r || {})) if (!keys.includes(k)) keys.push(k);
  return keys.slice(0, 8);
}
export const columnLabel = (k: string) => {
  const s = k.replace(/_usd$/, ' (USD)').replace(/_/g, ' ');
  return s.charAt(0).toUpperCase() + s.slice(1);
};
export function cellText(v: unknown): string {
  if (v === null || v === undefined || v === '') return '–';
  if (typeof v === 'number') return fmt(v);
  if (typeof v === 'boolean') return v ? 'Yes' : 'No';
  if (typeof v === 'object') return JSON.stringify(v);
  const s = String(v);
  return /^\d{4}-\d{2}-\d{2}T/.test(s) ? new Date(s).toLocaleString() : s;
}

// Examples for the empty Ask bar: the first example of the first entries of each area
export function starterQuestions(entries: AskEntry[], perArea = 1): string[] {
  const seen = new Map<string, number>();
  const out: string[] = [];
  for (const e of entries) {
    const n = seen.get(e.area) || 0;
    if (n >= perArea || !e.examples[0]) continue;
    seen.set(e.area, n + 1);
    out.push(e.examples[0]);
  }
  return out;
}

// ---------------------------------------------------------------- database and route calls
const call = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params, false);

export type AiPick = { picked: { id: string; params: Params } | null; ai: 'on' | 'off' | 'no_home' };

export const askApi = {
  catalog: () => call<AskCatalog>('platform_ask_catalog'),
  run: (id: string, params: Params, question: string | null, pickedBy: PickedBy) =>
    call<AskAnswer>('platform_ask_run', { p_id: id, p_params: params, p_question: question ? question.slice(0, MAX_QUESTION) : null, p_picked_by: pickedBy }),
  gap: (question: string, reason: GapReason = 'no_match') => call<GapResult>('platform_ask_gap', { p_question: question.slice(0, 300), p_reason: reason }),
  gaps: (limit = 50) => call<AskGap[]>('platform_ask_gaps', { p_limit: limit }),
  // The optional AI picker (pages/api/platform/ask): only when ErpJoy's own company switched AI on
  aiPick: async (question: string): Promise<AiPick> => {
    const { data } = await getSupabase().auth.getSession();
    const response = await fetch('/api/platform/ask', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
      body: JSON.stringify({ question: question.slice(0, MAX_QUESTION) })
    }).catch(() => null);
    if (!response) return { picked: null, ai: 'off' };
    const json = await response.json().catch(() => null);
    if (!response.ok) throw new Error(json?.error || 'The AI helper did not answer');
    return json as AiPick;
  }
};
