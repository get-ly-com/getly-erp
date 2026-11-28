// "Describe it": plain English -> a workflow in the EXISTING engine's vocabulary (migration 1153).
// Rules only, no AI. Anything outside that vocabulary is reported as "not understood", never guessed.
// The engine knows: a trigger (core.events type such as invoice.created), up to 10 conditions
// {field, op, value} with ops equals / not_equals / contains / greater_than / less_than / is_set / is_empty,
// and 1-5 actions: notify (roles and/or people, title, body) or webhook (public https address).
// It has no delays, emails, tasks, assignments or status changes, so those phrases are refused.
// validateWorkflow is also used on AI output (Settings -> AI opt-in) so both paths share one vocabulary.

export type Cond = { field: string; op: string; value: string };
export type NotifyAction = { type: 'notify'; roles: string[]; users: string[]; title: string; body: string; link: string };
export type WebhookAction = { type: 'webhook'; url: string };
export type Action = NotifyAction | WebhookAction;
export type ParsedWorkflow = { name: string; event_type: string; conditions: Cond[]; actions: Action[]; is_active: false };
export type ParseResult = {
  workflow: ParsedWorkflow | null; // null unless a trigger and at least one action were understood
  complete: boolean; // workflow present and nothing left "not understood"
  notUnderstood: string[];
  sensitive: string[]; // reasons this needs explicit approval before it can be switched on
  plain: string; // the workflow read back in plain English
};

export const EVENT_LABEL: Record<string, string> = {
  'invoice.created': 'An invoice is created', 'invoice.sent': 'An invoice is sent', 'invoice.void': 'An invoice is voided',
  'payment.received': 'A customer payment comes in', 'payment.made': 'A supplier is paid', 'payment.voided': 'A payment is voided',
  'bill.created': 'A bill is entered', 'bill.open': 'A bill is approved', 'bill.void': 'A bill is voided',
  'po.draft': 'A purchase order is drafted', 'po.pending': 'A purchase order waits for approval', 'po.approved': 'A purchase order is approved',
  'po.rejected': 'A purchase order is rejected', 'po.billed': 'A purchase order is billed', 'po.received': 'A purchase order is received',
  'quote.draft': 'A quote is drafted', 'quote.sent': 'A quote is sent', 'quote.accepted': 'A quote is accepted', 'quote.declined': 'A quote is declined',
  'request.draft': 'A purchase request is drafted', 'request.pending': 'A purchase request waits for approval', 'request.approved': 'A purchase request is approved',
  'request.rejected': 'A purchase request is rejected', 'request.cancelled': 'A purchase request is cancelled',
  'order.confirmed': 'A sales order is confirmed',
  'job.completed': 'A field job is completed', 'job.invoiced': 'A field job is invoiced', 'stock.low': 'Stock runs low'
};
export const OPS = ['equals', 'not_equals', 'contains', 'greater_than', 'less_than', 'is_set', 'is_empty'] as const;
export const OP_LABEL: Record<string, string> = { equals: 'is', not_equals: 'is not', contains: 'contains', greater_than: 'is more than', less_than: 'is less than', is_set: 'is filled in', is_empty: 'is empty' };
export const ROLES = ['owner', 'admin', 'accountant', 'member', 'viewer'] as const;

// Record words -> event prefix, and for each prefix the status words -> event type.
const RECORDS: [RegExp, string][] = [
  [/\b(purchase orders?|p\.?o\.?s?)\b/, 'po'],
  [/\b(purchase requests?|requisitions?)\b/, 'request'],
  [/\b(sales orders?|orders?)\b/, 'order'],
  [/\b(field jobs?|jobs?|work orders?)\b/, 'job'],
  [/\b(invoices?)\b/, 'invoice'],
  [/\b(bills?|supplier invoices?)\b/, 'bill'],
  [/\b(quotes?|quotations?|estimates?)\b/, 'quote'],
  [/\b(payments?)\b/, 'payment'],
  [/\b(stock|inventory)\b/, 'stock']
];
const STATUS: Record<string, [RegExp, string][]> = {
  invoice: [[/\b(created|new|added|raised|made)\b/, 'created'], [/\b(sent|emailed)\b/, 'sent'], [/\b(voided|void|cancelled|canceled)\b/, 'void']],
  bill: [[/\b(created|new|added|entered|recorded)\b/, 'created'], [/\b(approved|open|opened)\b/, 'open'], [/\b(voided|void|cancelled|canceled)\b/, 'void']],
  payment: [[/\b(received|comes in|come in|arrives|in)\b/, 'received'], [/\b(made|sent|paid out)\b/, 'made'], [/\b(voided|void|reversed)\b/, 'voided']],
  po: [[/\b(drafted|draft|created|new)\b/, 'draft'], [/\b(pending|waits? for approval|needs approval|submitted)\b/, 'pending'], [/\b(approved)\b/, 'approved'],
    [/\b(rejected|declined)\b/, 'rejected'], [/\b(billed)\b/, 'billed'], [/\b(received|delivered)\b/, 'received']],
  quote: [[/\b(drafted|draft|created|new)\b/, 'draft'], [/\b(sent)\b/, 'sent'], [/\b(accepted|won|signed)\b/, 'accepted'], [/\b(declined|rejected|lost)\b/, 'declined']],
  request: [[/\b(drafted|draft|created|new)\b/, 'draft'], [/\b(pending|waits? for approval|needs approval|submitted)\b/, 'pending'], [/\b(approved)\b/, 'approved'],
    [/\b(rejected|declined)\b/, 'rejected'], [/\b(cancelled|canceled)\b/, 'cancelled']],
  order: [[/\b(confirmed|placed)\b/, 'confirmed']],
  job: [[/\b(completed|complete|done|finished)\b/, 'completed'], [/\b(invoiced|billed)\b/, 'invoiced']],
  stock: [[/\b(low|runs? low|running low|below (the )?reorder)\b/, 'low']]
};
// Whole-trigger phrasings that don't follow "<record> is <status>"
const TRIGGER_PHRASES: [RegExp, string][] = [
  [/\b(a |the )?customer pays\b|\bwe (get|are) paid\b|\bwe receive (a )?payment\b/, 'payment.received'],
  [/\bwe pay (a )?supplier\b|\b(a |the )?supplier is paid\b/, 'payment.made'],
  [/\b(stock|inventory|an item|a product) (runs|is running|goes|gets|is) low\b/, 'stock.low']
];

// Phrases the engine cannot do. Each gives the reason shown to the person.
const UNSUPPORTED: [RegExp, string][] = [
  [/\boverdue\b/, '"overdue" is not something a workflow can start from yet (workflows start the moment an event happens)'],
  [/\b(after|wait|in|within) (\d+|an?|one|two|three) (minutes?|hours?|days?|weeks?|months?)\b|\b(\d+|an?) (minutes?|hours?|days?|weeks?) (later|after)\b/, 'delays are not supported: workflows run the moment the event happens'],
  [/\b(every|each) (day|morning|week|month|monday|tuesday|wednesday|thursday|friday)\b|\bdaily\b|\bweekly\b|\bmonthly\b/, 'schedules are not supported here: workflows start from an event'],
  [/\b(e-?mail|emails)\b/, 'sending email is not a workflow action (use Notify people, or a webhook)'],
  [/\b(sms|text message|whatsapp|call)\b/, 'texts, WhatsApp and calls are not workflow actions'],
  [/\bassign\b/, 'assigning records is not a workflow action'],
  [/\b(create|add|open) (a |an )?(task|todo|to-do|ticket)\b/, 'creating tasks is not a workflow action'],
  [/\b(update|change|set) (the |its )?status\b|\bmark (it|them|the \w+) (as )?\w+/, 'changing a status is not a workflow action'],
  [/\b(delete|remove|erase|archive)\b/, 'deleting records is not a workflow action'],
  [/\brun payroll\b|\bpayroll\b/, 'payroll is not a workflow action'],
  [/\b(pay|refund|charge|transfer)\b(?! (is|was|are) )/, 'paying, refunding or moving money is not a workflow action']
];

const SENSITIVE: [RegExp, string][] = [
  [/\b(pay|pays|paying|payment|payments|refund|charge|transfer)\b/, 'mentions payments'],
  [/\bpayroll|salar(y|ies)|wages?\b/, 'mentions payroll'],
  [/\b(delete|remove|erase)\b/, 'mentions deleting'],
  [/\b(all|every|each) (of (our|the) )?customers?\b|\ball clients\b/, 'mentions sending to all customers']
];

const ACTION_VERB = /^(please )?(notify|tell|alert|warn|inform|ping|let|message|remind|send|post|forward|push|call|e-?mail|text|sms|whatsapp|assign|create|add|open|update|change|set|mark|delete|remove|erase|archive|pay|refund|charge|transfer|run)\b/;

const ROLE_WORDS: [RegExp, string[]][] = [
  [/\b(everyone|everybody|all staff|the whole team|all users)\b/, [...ROLES]],
  [/\bowners?\b/, ['owner']],
  [/\badmins?\b|\badministrators?\b/, ['admin']],
  [/\baccountants?\b|\bbookkeepers?\b|\bfinance team\b/, ['accountant']],
  [/\bmembers?\b/, ['member']],
  [/\bviewers?\b/, ['viewer']]
];

const fieldOk = (f: string) => /^[a-zA-Z0-9_.]{1,60}$/.test(f);
const FIELD_ALIAS: Record<string, string> = { it: 'amount', total: 'amount', value: 'amount', 'the amount': 'amount', 'the total': 'amount', price: 'amount' };

// Ordered: longer phrases first.
const OP_PHRASES: [RegExp, string][] = [
  [/^(.*?)\s+(?:is |are )?(?:more than|greater than|over|above|bigger than|exceeds|higher than|>)\s+(.+)$/, 'greater_than'],
  [/^(.*?)\s+(?:is |are )?(?:less than|under|below|smaller than|lower than|<)\s+(.+)$/, 'less_than'],
  [/^(.*?)\s+(?:is not|isn't|is no|does not equal|doesn't equal|!=)\s+(.+)$/, 'not_equals'],
  [/^(.*?)\s+(?:contains|includes|mentions|has)\s+(.+)$/, 'contains'],
  [/^(.*?)\s+(?:is empty|is blank|is missing|is not set|isn't set)$/, 'is_empty'],
  [/^(.*?)\s+(?:is set|is filled in|is filled|is present|exists)$/, 'is_set'],
  [/^(.*?)\s+(?:is|equals|=|==)\s+(.+)$/, 'equals']
];

function cleanValue(v: string): string {
  return v.trim().replace(/^["'‘“]|["'’”]$/g, '').replace(/^(usd|eur|gbp|sar|aed|\$|£|€)\s*(?=[\d.])/i, '').replace(/(?<=\d)\s*(usd|eur|gbp|sar|aed|dollars|pounds|euros)$/i, '').trim();
}

export function parseCondition(clause: string): Cond | null {
  let c = clause.trim().replace(/^(but )?(only )?(if|when|where|and|provided)\s+/, '').replace(/^(the )/, '').trim();
  // Shorthand: "over 10000" / "it's over 10000"
  const short = c.match(/^(?:it'?s |it is )?(over|above|more than|under|below|less than)\s+([\d.]+)$/);
  if (short) return { field: 'amount', op: /over|above|more/.test(short[1]) ? 'greater_than' : 'less_than', value: short[2] };
  for (const [re, op] of OP_PHRASES) {
    const m = c.match(re);
    if (!m) continue;
    const rawField = m[1].trim().replace(/^(the|its|it's)\s+/, '');
    const field = FIELD_ALIAS[rawField] || FIELD_ALIAS[m[1].trim()] || rawField.replace(/\s+/g, '_');
    if (!fieldOk(field) || field.split('_').length > 4) return null;
    if (op === 'is_set' || op === 'is_empty') return { field, op, value: '' };
    const value = cleanValue(m[2]);
    if (!value) return null;
    if ((op === 'greater_than' || op === 'less_than') && !/^-?\d+(\.\d+)?$/.test(value)) return null;
    return { field, op, value };
  }
  return null;
}

export function parseTrigger(clause: string): string | null {
  const c = clause.replace(/^(when|whenever|every time|each time|once|if)\s+/, '');
  for (const [re, ev] of TRIGGER_PHRASES) if (re.test(c)) return ev;
  for (const [re, prefix] of RECORDS) {
    if (!re.test(c)) continue;
    const rest = c.replace(re, ' ');
    for (const [sre, status] of STATUS[prefix] || []) if (sre.test(rest)) return `${prefix}.${status}`;
    return null; // record known, status not
  }
  return null;
}

function parseAction(clause: string, quoted: string[], opts: { me?: string }): Action | null {
  const c = clause.trim();
  const url = c.match(/https?:\/\/\S+/)?.[0];
  if (/^(please )?(send|post|forward|push)\b/.test(c) && url) {
    if (!/^https:\/\/[^\s/]+\.[^\s/]+/.test(url) || /^https:\/\/(localhost|127\.|10\.|192\.168\.|169\.254\.|\[)/.test(url)) return null;
    return { type: 'webhook', url };
  }
  if (!/^(please )?(notify|tell|alert|warn|inform|ping|let|message|remind)\b/.test(c)) return null;
  const roles = new Set<string>();
  for (const [re, rs] of ROLE_WORDS) if (re.test(c)) rs.forEach((r) => roles.add(r));
  const users: string[] = [];
  if (/\bme\b/.test(c) && opts.me) users.push(opts.me);
  if (roles.size === 0 && users.length === 0) return null;
  // Anything addressed to someone the engine can't resolve (managers, a name) is not guessed
  const leftover = c.replace(/^(please )?(notify|tell|alert|warn|inform|ping|let|message|remind)\b/, '')
    .replace(/\bsaying\b.*$|\bwith (the )?message\b.*$|\bknow\b.*$|"[^"]*"|\u0000\d+\u0000/g, '')
    .replace(/\b(everyone|everybody|all staff|the whole team|all users|owners?|admins?|administrators?|accountants?|bookkeepers?|finance team|members?|viewers?|me|the|every|all|each|and|or|our|my|us|in get-ly|in getly|about it|about this|it|them)\b/g, '')
    .replace(/[,&]/g, '').trim();
  if (leftover) return null;
  const q = c.match(/\u0000(\d+)\u0000/);
  const body = q ? quoted[Number(q[1])] : (c.match(/\bsaying\s+(.+)$/)?.[1] || '').trim();
  return { type: 'notify', roles: ROLES.filter((r) => roles.has(r)), users, title: '', body: body.slice(0, 500), link: '' };
}

export function describeWorkflow(w: { event_type: string; conditions: Cond[]; actions: Action[] } | null): string {
  if (!w) return '';
  const when = (EVENT_LABEL[w.event_type] || w.event_type).replace(/^./, (s) => s.toLowerCase());
  const conds = w.conditions.map((c) => `${c.field.replace(/_/g, ' ')} ${OP_LABEL[c.op] || c.op}${c.value ? ` ${c.value}` : ''}`);
  const acts = w.actions.map((a) => a.type === 'webhook' ? `send the details to ${a.url}`
    : `notify ${[...a.roles.map((r) => `every ${r}`), ...(a.users.length ? [a.users.length === 1 ? 'you' : `${a.users.length} people`] : [])].join(' and ')} in Get-ly (“${a.title}”${a.body ? `: ${a.body}` : ''})`);
  return `When ${when}${conds.length ? `, and only if ${conds.join(' and ')}` : ''}, ${acts.join(', then ')}.`;
}

export function sensitiveReasons(description: string, actions: Action[]): string[] {
  const t = description.toLowerCase();
  const out = SENSITIVE.filter(([re]) => re.test(t)).map(([, why]) => why);
  if (actions.some((a) => a.type === 'webhook')) out.push('sends company data to another app');
  return Array.from(new Set(out));
}

// Checks any candidate (rule parser or AI) against the engine's vocabulary. Bad pieces go to notUnderstood.
export function validateWorkflow(input: any, description: string, opts: { memberIds?: string[] } = {}): ParseResult {
  const notUnderstood: string[] = Array.isArray(input?.not_understood) ? input.not_understood.map((x: any) => String(x).slice(0, 200)).filter(Boolean) : [];
  const event = typeof input?.event_type === 'string' && EVENT_LABEL[input.event_type] ? input.event_type : null;
  if (!event) notUnderstood.push(input?.event_type ? `what starts it (“${String(input.event_type).slice(0, 60)}” is not a known event)` : 'what starts it');
  const conditions: Cond[] = [];
  for (const c of Array.isArray(input?.conditions) ? input.conditions : []) {
    const ok = c && typeof c.field === 'string' && fieldOk(c.field) && (OPS as readonly string[]).includes(c.op)
      && (c.op === 'is_set' || c.op === 'is_empty' || (typeof c.value === 'string' && c.value.trim() !== ''))
      && (!['greater_than', 'less_than'].includes(c.op) || /^-?\d+(\.\d+)?$/.test(String(c.value).trim()));
    if (ok) conditions.push({ field: c.field, op: c.op, value: c.op === 'is_set' || c.op === 'is_empty' ? '' : String(c.value).trim() });
    else notUnderstood.push(`a condition (${JSON.stringify(c).slice(0, 80)})`);
  }
  if (conditions.length > 10) notUnderstood.push('more than 10 conditions');
  const actions: Action[] = [];
  for (const a of Array.isArray(input?.actions) ? input.actions : []) {
    if (a?.type === 'notify') {
      const roles = (Array.isArray(a.roles) ? a.roles : []).filter((r: any) => (ROLES as readonly string[]).includes(r));
      const users = (Array.isArray(a.users) ? a.users : []).filter((u: any) => typeof u === 'string' && (!opts.memberIds || opts.memberIds.includes(u)));
      if (roles.length + users.length === 0 || roles.length !== (a.roles?.length || 0) || users.length !== (a.users?.length || 0)) { notUnderstood.push('who to notify'); continue; }
      actions.push({ type: 'notify', roles, users, title: String(a.title || '').slice(0, 200), body: String(a.body || '').slice(0, 500), link: '' });
    } else if (a?.type === 'webhook' && typeof a.url === 'string' && /^https:\/\/[^\s/]+\.[^\s/]+/.test(a.url) && !/^https:\/\/(localhost|127\.|10\.|192\.168\.|169\.254\.|\[)/i.test(a.url)) {
      actions.push({ type: 'webhook', url: a.url });
    } else notUnderstood.push(`an action (${JSON.stringify(a).slice(0, 80)})`);
  }
  if (actions.length > 5) notUnderstood.push('more than five actions');
  if (actions.length === 0 && !notUnderstood.some((x) => /action|notify/.test(x))) notUnderstood.push('what to do');
  const title = event ? EVENT_LABEL[event] : '';
  for (const a of actions) if (a.type === 'notify' && !a.title) a.title = title;
  const workflow = event && actions.length ? { name: title, event_type: event, conditions: conditions.slice(0, 10), actions: actions.slice(0, 5), is_active: false as const } : null;
  return { workflow, complete: Boolean(workflow) && notUnderstood.length === 0, notUnderstood, sensitive: sensitiveReasons(description, actions), plain: describeWorkflow(workflow) };
}

// The rule parser.
export function parseDescription(text: string, opts: { me?: string } = {}): ParseResult {
  const quoted: string[] = [];
  let t = ` ${String(text || '').slice(0, 1000)} `
    .replace(/["“]([^"”]{1,500})["”]/g, (_, q) => { quoted.push(q); return ` \u0000${quoted.length - 1}\u0000 `; })
    .toLowerCase()
    .replace(/(\d),(?=\d{3}\b)/g, '$1')
    .replace(/\s+/g, ' ').trim().replace(/[.!]+$/, '');
  const notUnderstood: string[] = [];
  if (!t) return { workflow: null, complete: false, notUnderstood: ['the description is empty'], sensitive: [], plain: '' };

  // Refuse what the engine can't do before anything is mapped.
  for (const [re, why] of UNSUPPORTED) {
    const m = t.match(re);
    if (m) notUnderstood.push(`“${m[0]}”: ${why}`);
  }

  // Split into clauses: commas, "then", "and then", sentence breaks; then split "if/only if/where" and "and <verb>" off.
  const clauses = t
    .split(/\s*(?:[,;]|\.\s|\band then\b|\bthen\b)\s*/)
    .flatMap((s) => s.split(/(?<!\bonly|\bbut)\s+(?=(?:but )?(?:only )?if\b|where\b|provided\b)/))
    .flatMap((s) => s.split(/(?<!^|\band)\s+(?=(?:please )?(?:notify|tell|alert|warn|inform|ping|remind)\b)/))
    .flatMap((s) => s.split(/\s+and\s+(?=(?:please )?(?:notify|tell|alert|warn|inform|ping|let|message|remind|send|post|forward|push|e-?mail|assign|create|update|delete|pay)\b)/))
    .flatMap((s) => s.split(/\s+and\s+(?=(?:the |its )?[a-z_]+(?: [a-z_]+){0,2} (?:is|are|contains|includes|equals|>|<)\b)/))
    .map((s) => s.trim()).filter(Boolean);

  let event: string | null = null;
  const conditions: Cond[] = [];
  const actions: Action[] = [];
  let mode: 'start' | 'cond' = 'start';
  for (const raw of clauses) {
    const c = raw.replace(/^and\s+/, '');
    if (!event && (/^(when|whenever|every time|each time|once)\b/.test(c) || (mode === 'start' && !ACTION_VERB.test(c) && !/^(if|only if|where|but)\b/.test(c)))) {
      const ev = parseTrigger(c);
      if (ev) { event = ev; mode = 'cond'; continue; }
      if (!notUnderstood.some((x) => x.includes(c) || c.includes(x.split('”')[0].slice(1)))) notUnderstood.push(`“${raw}”: not a known event to start from`);
      mode = 'cond';
      continue;
    }
    if (ACTION_VERB.test(c)) {
      const a = parseAction(c, quoted, opts);
      if (a) actions.push(a);
      else if (!UNSUPPORTED.some(([re]) => re.test(c))) notUnderstood.push(`“${raw.replace(/\u0000\d+\u0000/g, '"…"')}”: not an action workflows can do (they can notify owners, admins, accountants, members or viewers in Get-ly, or send to a webhook)`);
      continue;
    }
    if (/^(but )?(only )?(if|where|provided)\b/.test(c) || (event && mode === 'cond')) {
      // An "if" before any trigger may itself be the trigger ("if a quote is accepted, ...")
      if (!event && /^if\b/.test(c)) { const ev = parseTrigger(c); if (ev) { event = ev; mode = 'cond'; continue; } }
      if (UNSUPPORTED.some(([re]) => re.test(c))) continue; // already reported
      const cond = parseCondition(c);
      if (cond) conditions.push(cond);
      else notUnderstood.push(`“${raw}”: not a condition I can check`);
      continue;
    }
    if (!UNSUPPORTED.some(([re]) => re.test(c))) notUnderstood.push(`“${raw}”`);
  }

  const r = validateWorkflow({ event_type: event, conditions, actions }, text, {});
  // validateWorkflow's own complaints about missing trigger/action are only useful when nothing more specific was said
  const extra = r.notUnderstood.filter((x) => !(notUnderstood.length && (x === 'what starts it' || x === 'what to do')));
  const all = Array.from(new Set([...notUnderstood, ...extra]));
  return { ...r, notUnderstood: all, complete: Boolean(r.workflow) && all.length === 0 };
}
