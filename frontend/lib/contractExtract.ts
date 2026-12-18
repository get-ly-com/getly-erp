// Reads the key terms out of an old contract's text with plain rules, no AI.
// Used by the bulk import (Settings-free, runs in the browser; migration 8500 stores the result for review).
// Rule: never invent. A field we can't find stays null with confidence 0; a value we had to work out
// (an end date from "2 years") gets a lower confidence so a person checks it.

export const HIGH = 0.85;

export type Field<T> = { value: T | null; confidence: number; evidence: string | null };
export type ContractKind = 'customer' | 'vendor' | 'nda' | 'partner' | 'employment' | 'other';
export type Extracted = {
  needs_ocr: boolean;
  title: Field<string>;
  kind: Field<ContractKind>;
  parties: Field<string[]>;
  counterparty: Field<string>;
  start_date: Field<string>;
  end_date: Field<string>;
  auto_renew: Field<boolean>;
  renewal_months: Field<number>;
  notice_days: Field<number>;
  value: Field<number>;
  currency: Field<string>;
  governing_law: Field<string>;
};

const none = <T>(): Field<T> => ({ value: null, confidence: 0, evidence: null });
const field = <T>(value: T, confidence: number, evidence: string | null): Field<T> => ({ value, confidence, evidence: evidence ? evidence.trim().slice(0, 240) : null });

const MONTHS = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december'];
const MONTH_RE = '(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)';
const monthIndex = (name: string) => MONTHS.findIndex((m) => m.startsWith(name.toLowerCase().slice(0, 3)));

const iso = (y: number, m: number, d: number): string | null => {
  if (y < 1900 || y > 2200 || m < 1 || m > 12 || d < 1) return null;
  const date = new Date(Date.UTC(y, m - 1, d));
  if (date.getUTCMonth() !== m - 1 || date.getUTCDate() !== d) return null;
  return date.toISOString().slice(0, 10);
};

// One regex for every date shape we read; group layout is resolved in toIso.
const DATE_SRC = [
  '(\\d{4})-(\\d{1,2})-(\\d{1,2})',
  '(\\d{1,2})[/.](\\d{1,2})[/.](\\d{4})',
  `(\\d{1,2})(?:st|nd|rd|th)?(?:\\s+day)?(?:\\s+of)?\\s+${MONTH_RE}\\.?,?\\s+(\\d{4})`,
  `${MONTH_RE}\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?,?\\s+(\\d{4})`,
].join('|');
const dateRe = () => new RegExp(DATE_SRC, 'gi');

const toIso = (m: RegExpExecArray): string | null => {
  if (m[1]) return iso(+m[1], +m[2], +m[3]);
  if (m[4]) return iso(+m[6], +m[5], +m[4]); // day first: 01/03/2024 is 1 March
  if (m[7]) return iso(+m[9], monthIndex(m[8]) + 1, +m[7]);
  if (m[10]) return iso(+m[12], monthIndex(m[10]) + 1, +m[11]);
  return null;
};

export const parseDate = (text: string): string | null => {
  const m = new RegExp(`^\\s*(?:${DATE_SRC})\\s*$`, 'i').exec(text);
  return m ? toIso(m) : null;
};

type Found = { iso: string; index: number; raw: string };
const findDates = (text: string): Found[] => {
  const out: Found[] = [];
  const re = dateRe();
  let m: RegExpExecArray | null;
  while ((m = re.exec(text))) {
    const value = toIso(m);
    if (value) out.push({ iso: value, index: m.index, raw: m[0] });
  }
  return out;
};

// First date that starts within `reach` characters after one of the keyword matches.
const dateAfter = (text: string, dates: Found[], keyword: RegExp, reach = 60): Found & { evidence: string } | null => {
  const re = new RegExp(keyword.source, 'gi');
  let m: RegExpExecArray | null;
  while ((m = re.exec(text))) {
    const end = m.index + m[0].length;
    const hit = dates.find((d) => d.index >= m!.index && d.index - end <= reach);
    if (hit) return { ...hit, evidence: text.slice(m.index, hit.index + hit.raw.length) };
  }
  return null;
};

const WORDS: Record<string, number> = {
  one: 1, two: 2, three: 3, four: 4, five: 5, six: 6, seven: 7, eight: 8, nine: 9, ten: 10, eleven: 11, twelve: 12,
  fifteen: 15, eighteen: 18, twenty: 20, thirty: 30, forty: 40, 'forty-five': 45, fortyfive: 45, sixty: 60, ninety: 90,
  'one hundred twenty': 120, 'one hundred and eighty': 180, 'one hundred eighty': 180,
};
// "sixty (60)", "60", "sixty" → 60
const NUM = '(?:[a-z][a-z\\- ]{0,30}?\\s*\\(\\s*\\d{1,4}\\s*\\)|\\d{1,4}|[a-z][a-z\\-]{2,20})';
const toNumber = (raw: string): number | null => {
  const inParens = /\((\s*\d+\s*)\)/.exec(raw);
  if (inParens) return Number(inParens[1]);
  if (/^\d+$/.test(raw.trim())) return Number(raw.trim());
  const word = raw.trim().toLowerCase();
  return WORDS[word] ?? null;
};

const addMonths = (start: string, months: number): string => {
  const [y, m, d] = start.split('-').map(Number);
  const date = new Date(Date.UTC(y, m - 1 + months, d));
  date.setUTCDate(date.getUTCDate() - 1);
  return date.toISOString().slice(0, 10);
};

const titleCase = (s: string) => s.toLowerCase().replace(/(^|[\s\-])([a-z])/g, (_, a, b) => a + b.toUpperCase());

const readTitle = (lines: string[]): Field<string> => {
  const line = lines.slice(0, 8).find((l) => /\b(agreement|contract|terms|deed|memorandum|lease|order form)\b/i.test(l) && l.length <= 120);
  if (!line) return none();
  const clean = line.replace(/\s+/g, ' ').trim();
  const shouty = clean === clean.toUpperCase();
  return field(shouty ? titleCase(clean) : clean, shouty ? 0.9 : 0.7, line);
};

const cleanParty = (raw: string) => raw
  .replace(/\(\s*(?:the\s+)?["“'‘][^)]*\)/g, '') // ("Customer")
  .replace(/\(\s*hereinafter[^)]*\)/gi, '')
  .replace(/,?\s*(?:a|an)\s+(?:company|corporation|limited liability company)\b.*$/i, '')
  .replace(/["“”'‘’]/g, '')
  .replace(/\s+/g, ' ')
  .replace(/^[\s,;:]+|[\s,;:.]+$/g, '')
  .trim();

const ROLE_SELLS = /\b(supplier|vendor|service provider|provider|contractor|consultant|seller|licensor|landlord)\b/i;
const ROLE_BUYS = /\b(customer|client|buyer|purchaser|licensee|tenant)\b/i;

const readParties = (flat: string) => {
  const m = /\bbetween\s+(.{2,160}?)\s+and\s+(.{2,160}?)(?:\.\s|;|\.$|$)/i.exec(flat);
  if (!m) return null;
  const a = cleanParty(m[1]);
  const b = cleanParty(m[2]);
  if (!a || !b || a.length > 120 || b.length > 120) return null;
  const roleOf = (raw: string) => /\(\s*(?:the\s+)?["“'‘]([^"”'’]+)["”'’]/.exec(raw)?.[1] || '';
  return { names: [a, b], roles: [roleOf(m[1]), roleOf(m[2])], evidence: m[0] };
};

const same = (a: string, b: string) => {
  const n = (s: string) => s.toLowerCase().replace(/[^a-z0-9]/g, '');
  return n(a) === n(b) || (n(b).length > 3 && n(a).includes(n(b))) || (n(a).length > 3 && n(b).includes(n(a)));
};

const CURRENCIES = ['AED', 'USD', 'EUR', 'GBP', 'SAR', 'QAR', 'KWD', 'OMR', 'BHD', 'PKR', 'INR', 'CAD', 'AUD', 'NZD', 'CHF', 'JPY', 'CNY', 'SGD', 'ZAR', 'EGP', 'TRY', 'MYR', 'NGN', 'KES'];
const SYMBOLS: Record<string, string> = { $: 'USD', '€': 'EUR', '£': 'GBP' };
const AMOUNT = '(\\d{1,3}(?:,\\d{3})+(?:\\.\\d{1,2})?|\\d+(?:\\.\\d{1,2})?)';

const readMoney = (flat: string): { value: Field<number>; currency: Field<string> } => {
  const code = `(${CURRENCIES.join('|')}|[$€£])`;
  const re = new RegExp(`${code}\\s?${AMOUNT}|${AMOUNT}\\s?(${CURRENCIES.join('|')})\\b`, 'g');
  const hits: { amount: number; currency: string; raw: string }[] = [];
  let m: RegExpExecArray | null;
  while ((m = re.exec(flat))) {
    const cur = m[1] || m[4];
    const amount = Number((m[2] || m[3]).replace(/,/g, ''));
    if (amount > 0) hits.push({ amount, currency: SYMBOLS[cur] || cur, raw: m[0] });
  }
  if (!hits.length) return { value: none(), currency: none() };
  const top = hits.reduce((a, b) => (b.amount > a.amount ? b : a));
  const distinct = new Set(hits.map((h) => h.amount)).size;
  const conf = distinct === 1 ? 0.75 : 0.5;
  return { value: field(top.amount, conf, top.raw), currency: field(top.currency, distinct === 1 ? 0.9 : 0.7, top.raw) };
};

const readNotice = (flat: string): Field<number> => {
  const re = new RegExp(`(?:not less than\\s+|at least\\s+)?(${NUM})\\s*(days?|months?)['’]?\\s*(?:prior\\s+|advance\\s+)?(?:written\\s+)?notice`, 'i');
  const m = re.exec(flat);
  if (!m) return none();
  const n = toNumber(m[1]);
  if (n === null) return none();
  const days = /month/i.test(m[2]) ? n * 30 : n;
  if (days > 730) return none();
  return field(days, /month/i.test(m[2]) ? 0.75 : 0.9, m[0]);
};

const readRenewal = (flat: string) => {
  const auto = /\b(automatic(?:ally)?\s+(?:be\s+)?renew|auto[- ]?renew|renew(?:ed|s)?\s+automatically|evergreen)/i.exec(flat);
  if (!auto) return { auto_renew: field(false, 0.5, null), renewal_months: none<number>() };
  const per = new RegExp(`(?:successive|further|additional|renewal)\\s+(?:periods?|terms?)\\s+of\\s+(${NUM})\\s*(months?|years?)`, 'i').exec(flat);
  const n = per ? toNumber(per[1]) : null;
  const months = n === null ? null : /year/i.test(per![2]) ? n * 12 : n;
  return {
    auto_renew: field(true, 0.9, auto[0]),
    renewal_months: months && months <= 120 ? field(months, 0.85, per![0]) : none<number>(),
  };
};

const readLaw = (flat: string): Field<string> => {
  const m = /governed by(?:,? and (?:shall be )?construed in accordance with,?)? the laws? of\s+(?:the\s+)?([A-Z][A-Za-z ,'-]{1,60}?)(?=[.;\n]|,? (?:without|and the courts|excluding)|$)/.exec(flat);
  return m ? field(m[1].trim().replace(/,$/, ''), 0.85, m[0]) : none();
};

const readKind = (flat: string, title: string | null, ourRole: string | null): Field<ContractKind> => {
  const head = `${title || ''} ${flat.slice(0, 400)}`;
  if (/non[- ]?disclosure|confidentiality agreement|\bNDA\b/i.test(head)) return field('nda', 0.9, null);
  if (/employment (agreement|contract)|contract of employment/i.test(head)) return field('employment', 0.9, null);
  if (/partnership|joint venture|reseller|referral agreement/i.test(head)) return field('partner', 0.7, null);
  if (ourRole && ROLE_SELLS.test(ourRole)) return field('customer', 0.85, null);
  if (ourRole && ROLE_BUYS.test(ourRole)) return field('vendor', 0.85, null);
  return field('other', 0.3, null);
};

export function extractContract(text: string, opts: { ourNames?: string[] } = {}): Extracted {
  const raw = String(text || '');
  const letters = (raw.match(/[A-Za-z]/g) || []).length;
  const empty: Extracted = {
    needs_ocr: true, title: none(), kind: none(), parties: none(), counterparty: none(), start_date: none(), end_date: none(),
    auto_renew: none(), renewal_months: none(), notice_days: none(), value: none(), currency: none(), governing_law: none(),
  };
  if (letters < 20) return empty;

  const lines = raw.split(/\r?\n/).map((l) => l.trim()).filter(Boolean);
  const flat = raw.replace(/\s+/g, ' ').trim();
  const dates = findDates(flat);
  const title = readTitle(lines);

  // Parties and which one is us
  const parties = readParties(flat);
  let counterparty: Field<string> = none();
  let ourRole: string | null = null;
  if (parties) {
    const ours = opts.ourNames?.length ? parties.names.findIndex((n) => opts.ourNames!.some((o) => same(n, o))) : -1;
    if (ours >= 0) {
      ourRole = parties.roles[ours] || null;
      counterparty = field(parties.names[1 - ours], 0.9, parties.evidence);
    } else {
      counterparty = field(parties.names[1], 0.55, parties.evidence);
    }
  }

  const start = dateAfter(flat, dates, /effective (?:date|as of|from|on)|made (?:on|as of)|entered into (?:as of|on)|dated|commenc\w* on|with effect from|start date/);
  let end_date: Field<string> = none();
  const end = dateAfter(flat, dates, /until|expir\w* on|end(?:s|ing)? on|terminat\w* on|end date|expiry date/, 40);
  if (end && (!start || end.iso >= start.iso)) {
    end_date = field(end.iso, 0.85, end.evidence);
  } else if (start) {
    const term = new RegExp(`(?:period|term) of\\s+(${NUM})\\s*(years?|months?)`, 'i').exec(flat);
    const n = term ? toNumber(term[1]) : null;
    if (n) end_date = field(addMonths(start.iso, /year/i.test(term![2]) ? n * 12 : n), 0.6, term![0]);
  }

  const money = readMoney(flat);
  const renewal = readRenewal(flat);
  return {
    needs_ocr: false,
    title,
    kind: readKind(flat, title.value, ourRole),
    parties: parties ? field(parties.names, 0.8, parties.evidence) : none(),
    counterparty,
    start_date: start ? field(start.iso, 0.9, start.evidence) : none(),
    end_date,
    auto_renew: renewal.auto_renew,
    renewal_months: renewal.renewal_months,
    notice_days: readNotice(flat),
    value: money.value,
    currency: money.currency,
    governing_law: readLaw(flat),
  };
}

// What the review form shows: flat strings a person can edit, filled from what we read.
export type ReviewForm = {
  title: string; counterparty: string; kind: ContractKind; start_date: string; end_date: string; value: string; currency: string;
  notice_days: string; auto_renew: boolean; renewal_months: string; governing_law: string;
};

const fileTitle = (fileName: string) => fileName.replace(/\.[a-z0-9]+$/i, '').replace(/[_-]+/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 200) || 'Imported contract';

export function toReviewForm(fields: Partial<Extracted>, fileName: string): ReviewForm {
  const v = <K extends keyof Extracted>(k: K) => (fields[k] as Field<unknown> | undefined)?.value;
  const s = (x: unknown) => (x === null || x === undefined ? '' : String(x));
  return {
    title: s(v('title')) || fileTitle(fileName),
    counterparty: s(v('counterparty')),
    kind: (v('kind') as ContractKind) || 'other',
    start_date: s(v('start_date')), end_date: s(v('end_date')),
    value: s(v('value')), currency: s(v('currency')),
    notice_days: s(v('notice_days')), auto_renew: v('auto_renew') === true,
    renewal_months: s(v('renewal_months')), governing_law: s(v('governing_law')),
  };
}

// Safe to accept without opening: we found who it is with and when it starts, both with high confidence,
// and anything else we filled in (end date, notice, value) is high confidence too.
export function isConfident(fields: Partial<Extracted>): boolean {
  if (!fields || fields.needs_ocr) return false;
  const ok = (k: keyof Extracted, required: boolean) => {
    const f = fields[k] as Field<unknown> | undefined;
    if (!f || f.value === null || f.value === undefined) return !required;
    return f.confidence >= HIGH;
  };
  return ok('counterparty', true) && ok('start_date', true) && ok('end_date', false) && ok('notice_days', false);
}
