// The command box's fast local parser. It turns typed or spoken English into a plan made of
// one of three fixed tools, the same tools the model fallback (pages/api/command/plan) may use:
//   navigate(path)            open an existing page, with a filter in the address
//   answer(key, params)       one of the safe questions in lib/askCatalogue
//   prepare(action, fields)   open an existing create form filled in, for a person to check
// Nothing here reads or writes data. Names ("Acme") are matched to records later, in the browser.

import { cleanParams, datesIn, isQuestion, route } from '@/lib/askCatalogue';
import type { Params, QuestionKey } from '@/lib/askCatalogue';
import type { PrepareKind } from '@/lib/prefill';

export type PrepareFields = {
  party?: string;          // customer, vendor, contact or company name as typed
  item?: string;           // a product or service name as typed
  description?: string;
  quantity?: number;
  unit_price?: number;
  date?: string;           // YYYY-MM-DD
  end_date?: string;
  title?: string;
  value?: number;
  low_stock?: boolean;     // purchase order: fill with everything at or below its reorder level
};

export type Plan =
  | { tool: 'navigate'; path: string; label: string }
  | { tool: 'answer'; key: QuestionKey; params: Params; label: string; link?: string }
  | { tool: 'prepare'; action: PrepareKind; fields: PrepareFields; label: string };

export const PREPARE_KINDS: PrepareKind[] = ['invoice', 'quote', 'purchase_order', 'bill', 'leave', 'expense', 'task', 'deal'];

export const KIND_LABEL: Record<PrepareKind, string> = {
  invoice: 'invoice', quote: 'quote', purchase_order: 'purchase order', bill: 'bill',
  leave: 'leave request', expense: 'expense', task: 'task', deal: 'deal'
};

const VERB = /^(?:please\s+|can you\s+|could you\s+|i want to\s+|i need to\s+|let'?s\s+)?(create|make|new|prepare|draft|raise|start|add|write|issue|book|request|log|record|submit|open a|set up|schedule|plan)\b/;
const ASK = /^(?:please\s+)?(find|show|list|which|what|who|whose|why|how|when|where|give me|tell me|are there|is there|do we|did we|any)\b/;

const KIND_WORDS: { kind: PrepareKind; test: RegExp }[] = [
  { kind: 'purchase_order', test: /\b(purchase orders?|p\.?o\.?s?\b|order (?:more|stock)|restock)/ },
  { kind: 'invoice', test: /\binvoices?\b/ },
  { kind: 'quote', test: /\b(quotes?|quotations?|estimates?|proposals?)\b/ },
  { kind: 'bill', test: /\b(bills?|supplier invoices?|vendor invoices?)\b/ },
  { kind: 'leave', test: /\b(leave|time off|day off|days off|holiday|vacation|sick day)\b/ },
  { kind: 'expense', test: /\b(expenses?|receipts?|spent|paid for)\b/ },
  { kind: 'deal', test: /\b(deals?|opportunit(?:y|ies))\b/ },
  { kind: 'task', test: /\b(tasks?|to-?dos?|reminders?|follow[- ]?ups?|calls?|meetings?)\b/ }
];

const iso = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const DAYS = ['sunday', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday'];

// "today", "tomorrow", "next friday", "on 2026-12-01", "in 3 days"
export function dayIn(text: string, todayIso: string): string | undefined {
  const t = text.toLowerCase();
  const today = new Date(`${todayIso}T00:00:00`);
  const exact = t.match(/\b(20\d{2}-\d{2}-\d{2})\b/);
  if (exact) return exact[1];
  if (/\btomorrow\b/.test(t)) return iso(new Date(today.getFullYear(), today.getMonth(), today.getDate() + 1));
  if (/\btoday\b/.test(t)) return todayIso;
  const inN = t.match(/\bin (\d{1,3}) days?\b/);
  if (inN) return iso(new Date(today.getFullYear(), today.getMonth(), today.getDate() + Number(inN[1])));
  const named = t.match(/\b(next|this|on)?\s*(sunday|monday|tuesday|wednesday|thursday|friday|saturday)\b/);
  if (named) {
    const want = DAYS.indexOf(named[2]);
    let ahead = (want - today.getDay() + 7) % 7 || 7;
    return iso(new Date(today.getFullYear(), today.getMonth(), today.getDate() + ahead));
  }
  return undefined;
}

const NUMBER = '(\\d+(?:[.,]\\d+)?)';
const money = (s: string) => Number(s.replace(/,/g, ''));

// Words that end a name: "for Acme for 3 hours", "for Acme at 50", "for Acme, due friday"
const NAME_STOP = /\s+(?:for|at|of|with|due|on|by|from|to|worth|valued|costing|@|x)\s+|\s*[,;.]\s*|\s+\d|\s+(?:tomorrow|today|next)\b|$/;

function partyIn(t: string, words: string[]): string | undefined {
  for (const word of words) {
    const at = t.search(new RegExp(`\\b${word}\\s+(?!(?:the\\s+)?(?:low|stock|items?|everything|all)\\b)`));
    if (at < 0) continue;
    const rest = t.slice(at + word.length).trimStart().replace(/^(?:the\s+)?(?:customer|client|vendor|supplier|company)\s+/, '');
    const end = rest.search(NAME_STOP);
    const name = (end >= 0 ? rest.slice(0, end) : rest).trim();
    if (name && !/^\d/.test(name) && name.length <= 80 && !/^(me|us|myself|tomorrow|today)$/.test(name)) return name;
  }
  return undefined;
}

function prepareFields(kind: PrepareKind, raw: string, todayIso: string): PrepareFields {
  const t = raw.toLowerCase().replace(/\s+/g, ' ').trim();
  const f: PrepareFields = {};
  const priceAt = t.match(new RegExp(`(?:\\bat|@|per hour|an hour|each)\\s*[$£€]?\\s*${NUMBER}`)) || t.match(new RegExp(`[$£€]\\s*${NUMBER}`));
  if (priceAt) f.unit_price = money(priceAt[1]);
  const qty = t.match(new RegExp(`\\b${NUMBER}\\s*(hours?|hrs?|h\\b|units?|pcs|pieces|days?|x\\b|boxes|items?|of\\b)?\\s*([a-z][a-z \\-]{1,60})?`));

  if (kind === 'invoice' || kind === 'quote' || kind === 'bill' || kind === 'purchase_order') {
    f.party = partyIn(t, kind === 'bill' || kind === 'purchase_order' ? ['from', 'to', 'for', 'with'] : ['for', 'to', 'with']);
    if (kind === 'purchase_order' && /\b(low stock|running low|reorder|restock|out of stock|stock that'?s low|low on)\b/.test(t)) f.low_stock = true;
    // "3 hours consulting", "10 x widgets", "5 boxes of paper"
    const lineMatch = t.match(new RegExp(`\\b${NUMBER}\\s*(hours?|hrs?|units?|pcs|pieces|days?|boxes|x)?\\s*(?:of\\s+)?([a-z][a-z \\-]{1,60}?)(?=\\s+(?:for|at|to|from|@|due|on)\\b|[,.;]|$)`));
    if (lineMatch && (!priceAt || lineMatch.index !== priceAt.index)) {
      const n = money(lineMatch[1]);
      if (n > 0 && n < 1_000_000 && !(priceAt && money(priceAt[1]) === n && t.indexOf(lineMatch[0]) > t.indexOf(priceAt[0]))) {
        f.quantity = n;
        const unit = lineMatch[2] || '';
        const what = (lineMatch[3] || '').trim().replace(/^(?:of)\s+/, '');
        if (what && !/^(hours?|days?|each|per)$/.test(what)) {
          f.description = /^hours?|hrs?$/.test(unit) ? `${what.replace(/^./, (c) => c.toUpperCase())} (hours)` : what.replace(/^./, (c) => c.toUpperCase());
          f.item = what;
        }
      }
    }
    if (!f.description) {
      const forWhat = t.match(/\bfor\s+([a-z][a-z \-]{2,60}?)\s+(?:for|to)\s+/);
      if (forWhat) f.description = forWhat[1].replace(/^./, (c) => c.toUpperCase());
    }
    const due = t.match(/\bdue\s+(.+)$/);
    if (due) f.end_date = dayIn(due[1], todayIso);
  } else if (kind === 'leave') {
    const from = t.match(/\bfrom\s+(.+?)\s+(?:to|until|till|through)\s+(.+)$/);
    if (from) { f.date = dayIn(from[1], todayIso); f.end_date = dayIn(from[2], todayIso); }
    else f.date = dayIn(t, todayIso);
    const days = t.match(/\b(\d{1,2})\s+days?\b/);
    if (days && f.date && !f.end_date) {
      const start = new Date(`${f.date}T00:00:00`);
      f.end_date = iso(new Date(start.getFullYear(), start.getMonth(), start.getDate() + Number(days[1]) - 1));
    }
    const why = t.match(/\b(?:for|because)\s+(?!\d)([a-z][a-z ']{2,80})$/);
    if (why && !dayIn(why[1], todayIso)) f.description = why[1].replace(/^./, (c) => c.toUpperCase());
  } else if (kind === 'expense') {
    const amount = t.match(new RegExp(`[$£€]\\s*${NUMBER}`)) || t.match(new RegExp(`\\b${NUMBER}\\b`));
    if (amount) f.value = money(amount[1]);
    const what = t.match(/\b(?:for|on)\s+(?!\d)([a-z][a-z \-]{2,60}?)(?=\s+(?:today|yesterday|tomorrow|on|at|from)\b|[,.;]|$)/);
    if (what) f.description = what[1].replace(/^./, (c) => c.toUpperCase());
    f.date = dayIn(t, todayIso) || todayIso;
  } else if (kind === 'deal') {
    const value = t.match(new RegExp(`(?:worth|valued at|value(?: of)?|for)\\s*[$£€]?\\s*${NUMBER}\\s*(k)?\\b`)) || t.match(new RegExp(`[$£€]\\s*${NUMBER}\\s*(k)?`));
    if (value) f.value = money(value[1]) * (value[2] ? 1000 : 1);
    f.party = partyIn(t, ['with', 'for']);
    f.title = f.party ? `${f.party.replace(/\b\w/g, (c) => c.toUpperCase())} deal` : undefined;
    f.date = dayIn(t, todayIso);
  } else if (kind === 'task') {
    const subject = raw.replace(VERB, '').replace(/^\s*(?:a|an|the)?\s*(?:new\s+)?(?:task|to-?do|reminder|follow[- ]?up)\s*(?:to|for|:)?\s*/i, '').trim();
    f.title = subject ? subject.replace(/\s+(?:tomorrow|today|next \w+|on \w+day|in \d+ days?)$/i, '').replace(/^./, (c) => c.toUpperCase()).slice(0, 200) : undefined;
    f.date = dayIn(t, todayIso) || todayIso;
    f.party = partyIn(t, ['with']);
  }
  if (!['invoice', 'quote', 'bill', 'purchase_order'].includes(kind)) delete f.unit_price;
  if (kind === 'invoice' || kind === 'quote') f.date = dayIn(t.replace(/\bdue\s+.+$/, ''), todayIso);
  return Object.fromEntries(Object.entries(f).filter(([, v]) => v !== undefined && v !== '')) as PrepareFields;
}

// Words worth checking on their own, before the question rules (which are broad)
const LOOKUPS: { test: RegExp; plan: (t: string, today: string) => Plan }[] = [
  { test: /\b(unpaid|outstanding|open)\s+(invoices?|sales)\b|\binvoices?\b.*\b(unpaid|not (?:been )?paid|outstanding)\b/, plan: () => ({ tool: 'navigate', path: '/dashboard/accounting?filter=unpaid', label: 'Invoices that are not paid yet' }) },
  { test: /\boverdue\s+invoices?\b|\binvoices?\b.*\b(overdue|late)\b|\bwho owes\b/, plan: () => ({ tool: 'navigate', path: '/dashboard/accounting?filter=overdue', label: 'Overdue invoices' }) },
  { test: /\bdraft\s+invoices?\b/, plan: () => ({ tool: 'navigate', path: '/dashboard/accounting?filter=draft', label: 'Draft invoices' }) },
  { test: /\b(unpaid|open|outstanding)\s+bills?\b|\bbills?\b.*\b(unpaid|to pay)\b/, plan: () => ({ tool: 'navigate', path: '/dashboard/accounting/bills?filter=unpaid', label: 'Bills not paid yet' }) },
  { test: /\boverdue\s+bills?\b|\bbills?\b.*\b(overdue|late)\b/, plan: () => ({ tool: 'navigate', path: '/dashboard/accounting/bills?filter=overdue', label: 'Overdue bills' }) },
  { test: /\b(delayed|late|overdue|missing)\s+(deliver(?:y|ies)|orders?|shipments?|purchase orders?|pos?)\b|\b(deliver(?:y|ies)|shipments?)\b.*\b(late|delayed)\b/, plan: () => ({ tool: 'navigate', path: '/dashboard/inventory/receiving?late=1', label: 'Deliveries past their expected date' }) },
  { test: /\b(running|run) (low|out)\b|\blow (on )?stock\b|\bout of stock\b|\bneed(s)? (re)?order|\bwhat should we reorder\b/, plan: () => ({ tool: 'answer', key: 'stock_to_reorder', params: {}, label: 'Stock at or below its reorder level', link: '/dashboard/inventory/reorder' }) },
  { test: /\bprofit\b.*\b(drop|fall|fell|down|lower|decline|shrink|worse)\b|\bwhy\b.*\b(profit|margin|loss)\b/, plan: (t, today) => ({ tool: 'answer', key: 'profit_by_month', params: cleanParams('profit_by_month', Object.keys(datesIn(t, today)).length ? datesIn(t, today) : datesIn('last 6 months', today)), label: 'Sales, costs and profit by month', link: '/dashboard/accounting/reports' }) },
  { test: /\b(business|company) (performance|health|doing)\b|\bhow (is|are) (the )?(business|we|things) doing\b|\bperformance\b/, plan: (t, today) => ({ tool: 'answer', key: 'profit_by_month', params: cleanParams('profit_by_month', Object.keys(datesIn(t, today)).length ? datesIn(t, today) : datesIn('last 6 months', today)), label: 'How the business is doing', link: '/dashboard/today' }) }
];

// True when the text reads like a command or question rather than a page or record name
export function looksLikeCommand(text: string): boolean {
  const t = text.toLowerCase().trim();
  if (t.length < 6) return false;
  return VERB.test(t) || ASK.test(t) || /\?$/.test(t) || t.split(/\s+/).length >= 4;
}

export function parseLocal(text: string, todayIso: string): Plan | null {
  const t = text.toLowerCase().replace(/\s+/g, ' ').trim();
  if (!t) return null;
  if (VERB.test(t) || (/^(invoice|quote|estimate|bill|po|purchase order|expense|leave|deal|task)\b/.test(t) && t.split(' ').length >= 3)) {
    const kind = KIND_WORDS.find((k) => k.test.test(t))?.kind;
    if (kind) {
      const fields = prepareFields(kind, text, todayIso);
      // Short form: "invoice acme 3 hours consulting"
      const bare = !VERB.test(t) && t.match(/^(?:invoice|quote|estimate|bill|po|purchase order|deal)\s+(?!for\b|to\b|from\b|with\b)([a-z][a-z&.' -]*?)(?=\s+\d|\s+(?:for|at|due)\b|$)/);
      if (!fields.party && bare && kind !== 'task' && kind !== 'leave' && kind !== 'expense') fields.party = bare[1].trim();
      return { tool: 'prepare', action: kind, fields, label: describePrepare(kind, fields) };
    }
  }
  // "prepare a purchase order for low stock" also arrives without a verb ("po for low stock")
  if (/\b(purchase orders?|p\.?o\.?)\b.*\blow\b/.test(t)) {
    const fields = prepareFields('purchase_order', text, todayIso);
    return { tool: 'prepare', action: 'purchase_order', fields: { ...fields, low_stock: true }, label: describePrepare('purchase_order', { ...fields, low_stock: true }) };
  }
  const lookup = LOOKUPS.find((l) => l.test.test(t));
  if (lookup) return lookup.plan(t, todayIso);
  if (ASK.test(t) || /\?$/.test(t)) {
    const rule = route(t, todayIso);
    if (rule && isQuestion(rule.key)) return { tool: 'answer', key: rule.key, params: rule.params, label: 'Answer from your books' };
  }
  return null;
}

export function describePrepare(kind: PrepareKind, f: PrepareFields): string {
  const bits: string[] = [];
  if (f.low_stock) bits.push('for everything running low');
  if (f.party) bits.push(`for ${f.party.replace(/\b\w/g, (c) => c.toUpperCase())}`);
  if (f.quantity && f.description) bits.push(`${f.quantity} × ${f.description}`);
  else if (f.description) bits.push(f.description);
  if (f.unit_price) bits.push(`at ${f.unit_price}`);
  if (f.value && (kind === 'deal' || kind === 'expense')) bits.push(`${f.value}`);
  if (f.title && kind === 'task') bits.push(f.title);
  if (f.date && (kind === 'leave' || kind === 'task')) bits.push(f.end_date && f.end_date !== f.date ? `${f.date} to ${f.end_date}` : f.date);
  return `Prepare ${/^[aeiou]/.test(KIND_LABEL[kind]) ? 'an' : 'a'} ${KIND_LABEL[kind]}${bits.length ? ` ${bits.join(', ')}` : ''}`;
}

// Checks a plan from anywhere (the model, an old log) before the browser acts on it
export function checkPlan(raw: any): Plan | null {
  if (!raw || typeof raw !== 'object') return null;
  const label = typeof raw.label === 'string' ? raw.label.slice(0, 160) : '';
  if (raw.tool === 'navigate' && typeof raw.path === 'string' && /^\/dashboard\/[a-z0-9\-/]*(\?[a-z0-9_=&\-]*)?$/i.test(raw.path) && !raw.path.includes('..')) {
    return { tool: 'navigate', path: raw.path, label: label || 'Open the page' };
  }
  if (raw.tool === 'answer' && typeof raw.key === 'string' && isQuestion(raw.key)) {
    return { tool: 'answer', key: raw.key, params: cleanParams(raw.key, raw.params), label: label || 'Answer from your books' };
  }
  if (raw.tool === 'prepare' && PREPARE_KINDS.includes(raw.action)) {
    const f = raw.fields && typeof raw.fields === 'object' ? raw.fields : {};
    const str = (v: any, n = 120) => (typeof v === 'string' && v.trim() ? v.trim().slice(0, n) : undefined);
    const num = (v: any) => (Number.isFinite(Number(v)) && Number(v) > 0 && Number(v) < 1e9 ? Number(v) : undefined);
    const day = (v: any) => (typeof v === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(v) ? v : undefined);
    const fields: PrepareFields = Object.fromEntries(Object.entries({
      party: str(f.party, 80), item: str(f.item, 80), description: str(f.description, 200), quantity: num(f.quantity),
      unit_price: num(f.unit_price), date: day(f.date), end_date: day(f.end_date), title: str(f.title, 200), value: num(f.value),
      low_stock: f.low_stock === true ? true : undefined
    }).filter(([, v]) => v !== undefined));
    return { tool: 'prepare', action: raw.action, fields, label: label || describePrepare(raw.action, fields) };
  }
  return null;
}
