// Row rules for the lead and expense lists on the Import screen. Expenses are booked in the
// accounts as they are saved, so anything that could be read two ways is refused, never guessed.
import { DATE_FORMATS, parseStatementDate } from './csv';

export type Get = (key: string) => string;
export type Built = { body?: any; key?: string; problem?: string };
export type ExpenseAccount = { id: string; code: string; name: string };

const MAX_AMOUNT = 1e10;
const PAGE = 1000;
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const TEXT_DATE = /^(\d{1,2}[ -][a-z]{3,9}[ ,-]+\d{4}|[a-z]{3,9} \d{1,2},? \d{4})$/i;

const lower = (value: unknown) => String(value ?? '').trim().toLowerCase();

// "2026-01-05T10:00:00" and "05/01/2026 10:00" carry a time we don't keep
const dayOnly = (value: string) => value.trim().replace(/^(\d{1,4}[-/.]\d{1,2}[-/.]\d{1,4})[T ].*$/, '$1');

// The date order, only when the dates themselves settle it. 03/04/2026 alone doesn't, and neither
// does a file holding both 13/04 and 04/25: '' means the person has to choose.
export const settledDateFormat = (values: string[]): string => {
  const slashed = values.map(dayOnly).map((text) => text.match(/^(\d{1,2})[-/.](\d{1,2})[-/.]\d{2,4}$/)).filter(Boolean);
  if (!slashed.length) return DATE_FORMATS[0];
  const dayFirst = slashed.some((m) => Number(m![1]) > 12);
  const monthFirst = slashed.some((m) => Number(m![2]) > 12);
  if (dayFirst === monthFirst) return '';
  return dayFirst ? DATE_FORMATS[1] : DATE_FORMATS[2];
};

export const importDate = (value: string, format: string): string | null => {
  const text = dayOnly(value);
  if (/^\d{4}[-/.]/.test(text)) return parseStatementDate(text, DATE_FORMATS[0]);
  if (/^\d{1,2}[-/.]\d{1,2}[-/.](\d{2}|\d{4})$/.test(text)) {
    return !format || format === DATE_FORMATS[0] ? null : parseStatementDate(text, format);
  }
  if (!TEXT_DATE.test(text)) return null;
  const parsed = new Date(`${text.replace(/[-,]/g, ' ')} UTC`);
  if (Number.isNaN(parsed.getTime())) return null;
  // 31 February rolls over to March; refuse it instead
  const day = Number(text.match(/\b\d{1,2}\b/)?.[0]);
  return parsed.getUTCDate() === day ? parsed.toISOString().slice(0, 10) : null;
};

// Reads 1,234.50 and 1.234,50, with a currency beside it. Anything else is refused: "1.234" and
// "10.500" could be read two ways, and "1.5k" isn't a plain number.
const BEFORE = /^(\p{L}{1,4}\.?)?\s*\p{Sc}?$/u;
const AFTER = /^\p{Sc}?([A-Z]{3}|cr|dr|kr\.?|rs\.?|zł|kč|ft|lei)?$/iu;

export const importAmount = (value: string): number | null => {
  const text = value.replace(/[\u2212\u2013]/g, '-').replace(/[\u00a0\u202f]/g, ' ').trim();
  const parts = text.match(/^(\D*)(\d(?:[\d.,' ]*\d)?)(\D*)$/);
  if (!parts) return null;
  const [before, after] = [parts[1], parts[3]].map((part) => part.replace(/[()-]/g, '').trim());
  if (!BEFORE.test(before) || /^[A-Z]{3}\.$/.test(before) || !AFTER.test(after) || /^(mil|mln|bln|thd)$/i.test(after)) return null;

  const digits = parts[2].replace(/(\d)[ '](?=\d{3}(\D|$))/g, '$1');
  let plain = '';
  if (/^(\d+|[1-9]\d{0,2}(,\d{2,3})*,\d{3})(\.(\d{1,2}|\d{2}00))?$/.test(digits)) plain = digits.replace(/,/g, '');
  else if (/^(\d+|[1-9]\d{0,2}(\.\d{3})+),\d{1,2}$/.test(digits)) plain = digits.replace(/\./g, '').replace(',', '.');
  if (!plain) return null;
  // Banks and card exports mark money coming back with brackets, a minus or CR
  const refund = /[()-]/.test(parts[1] + parts[3]) || /^cr$/i.test(after);
  return refund ? -Number(plain) : Number(plain);
};

export const buildLead = (get: Get): Built => {
  const email = lower(get('email'));
  const name = get('name') || `${get('first_name')} ${get('last_name')}`.trim() || email;
  if (!name) return { problem: 'No name or email' };
  if (email && !EMAIL.test(email)) return { problem: `The email "${email}" doesn't look right` };
  return {
    body: { name, email, phone: get('phone'), company: get('company'), job_title: get('job_title'), source: get('source') },
    key: email || `name:${lower(name)}`
  };
};

export const expenseKey = (row: { expense_date: string; amount: unknown; description?: string | null; category?: string | null }) =>
  [String(row.expense_date).slice(0, 10), Number(row.amount).toFixed(2), lower(row.description), lower(row.category)].join('|');

// An account can be given as its code, its name, or both ("6100 Travel")
const findAccount = (accounts: ExpenseAccount[], value: string) => {
  const wanted = lower(value);
  return accounts.find(({ code }) => lower(code) === wanted)
    || accounts.find(({ name }) => lower(name) === wanted)
    || accounts.find(({ code, name }) => lower(`${code} ${name}`) === wanted);
};

export const buildExpense = (get: Get, dateFormat: string, accounts: ExpenseAccount[]): Built => {
  const rawDate = get('date');
  const rawAmount = get('amount');
  const rawAccount = get('account');
  if (!rawDate) return { problem: 'No date' };
  const expense_date = importDate(rawDate, dateFormat);
  if (!expense_date) return { problem: `The date "${rawDate}" can't be read as ${dateFormat}` };
  if (!rawAmount) return { problem: 'No amount' };
  const amount = importAmount(rawAmount);
  if (amount === null) return { problem: `The amount "${rawAmount}" can't be read` };
  if (amount <= 0) return { problem: `The amount "${rawAmount}" isn't more than zero. Enter refunds by hand.` };
  if (amount >= MAX_AMOUNT) return { problem: `The amount "${rawAmount}" is too large` };
  const account = rawAccount ? findAccount(accounts, rawAccount) : undefined;
  if (rawAccount && !account) return { problem: `"${rawAccount}" isn't one of your expense accounts` };
  const body = {
    expense_date, amount, category: get('category') || null, description: get('description') || null,
    ...(account ? { account_id: account.id } : {})
  };
  return { body, key: expenseKey(body) };
};

// Two identical expenses on one day can both be real (two taxi rides), so the nth copy in the
// file is only a duplicate when n copies are already in the books.
export const numberRepeats = () => {
  const counts = new Map<string, number>();
  return (key: string) => {
    const n = (counts.get(key) || 0) + 1;
    counts.set(key, n);
    return `${key}#${n}`;
  };
};

// The database hands back a limited number of rows at a time. Missing some here would add
// the same record twice, so this reads on until there are none left.
export const readAllPages = async <T>(page: (from: number, to: number) => PromiseLike<{ data: T[] | null; error: any }>): Promise<T[]> => {
  const all: T[] = [];
  for (;;) {
    const { data, error } = await page(all.length, all.length + PAGE - 1);
    if (error) throw new Error(error.message || 'The records already here could not be read. Please try again.');
    if (!data?.length) return all;
    all.push(...data);
  }
};
