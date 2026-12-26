// Many partners at once (migration 9540): approval by rules, checks, batches and the messages partners send.
import { money } from './partnerMoney';
import type { Start } from './partnerWork';

export const KINDS = {
  accountant: 'Accountant or bookkeeper', consultant: 'Consultant or adviser', reseller: 'Software or IT reseller',
  referrer: 'I know business owners', other: 'Something else'
} as const;
export type Kind = keyof typeof KINDS;
export const KIND_SHORT: Record<Kind, string> = { accountant: 'Accountant', consultant: 'Consultant', reseller: 'Reseller', referrer: 'Referrer', other: 'Other' };

// Why an application was not approved by the rules
const REASONS: Record<string, string> = {
  same_website: 'Another partner has this website', same_phone: 'Another partner has this phone number', same_name: 'Same name as another partner in this country',
  same_connection: 'Third application from the same connection', daily_limit: 'Today’s limit for automatic approval was reached', approval_by_hand: 'Automatic approval is off'
};
export const reasonText = (reasons: string[]) => reasons.map((r) => REASONS[r] || r).join('. ') || 'Applied before approval by rules';
export const FLAGS: Record<string, string> = { same_payout: 'Shared payout account', own_company: 'Own company as a customer', many_refunds: 'Many refunds' };

export type Applicant = { id: string; company_name: string; contact_name: string | null; email: string; website: string | null; kind: Kind; home_country: string; fit_score: number; review_reasons: string[]; notes: string | null; created_at: string };
export type Flag = { id: string; kind: string; detail: string; created_at: string; partner: string; email: string };
export type ScaleSettings = { auto_approve: boolean; auto_approve_daily: number; min_payout: number; payout_wait_days: number };
export type Funnel = Record<'applied' | 'approved' | 'signed_in' | 'agreed' | 'first_deal' | 'earning', number>;
export type Inbox = { review_count: number; review: Applicant[]; flag_count: number; flags: Flag[]; intros: number; emails: { waiting: number; failed: number; error: string | null };
  settings: ScaleSettings; agreement: boolean; funnel: Funnel; joined: { week: string; partners: number }[] };
export type PartnerRow = { id: string; company_name: string; email: string; kind: Kind; home_country: string; tier: string; tier_locked: boolean; status: string; countries: string[];
  open_leads: number; customers: number; won: number; held: boolean; leads_ok: boolean; start: Start; last_activity_at: string | null };
export type PartnerPage = { total: number; page: number; partners: PartnerRow[] };
export const PAGE = 50;

export type ReadyBatch = { currency: string; method: 'bank' | 'wise' | 'paypal'; payouts: number; total: number };
export type Batch = ReadyBatch & { id: string; number: number; started_at: string; finished_at: string | null; not_sent: number };
export type Batches = { ready: ReadyBatch[]; waiting: { changed: number; held: number; no_details: number; small: number }; batches: Batch[] };
export type FileRow = { reference: string; partner: string; account_name: string; method: string; amount: number; currency: string; changed: boolean; shown: boolean; details: string | null };
export type BatchRow = Pick<FileRow, 'reference' | 'partner' | 'amount' | 'currency' | 'shown'>;

// Rows whose account changed after the batch started are not in the file. One that was in an earlier file may already be paid.
export function bankFile(rows: FileRow[]): { lines: (string | number)[][]; left: FileRow[] } {
  const send = rows.filter((r) => !r.changed && r.details);
  return {
    lines: [['Reference', 'Name on the account', 'Account', 'Amount', 'Currency', 'Partner'],
      ...send.map((r) => [r.reference, r.account_name, String(r.details).replace(/\s*\n\s*/g, ', '), Number(r.amount).toFixed(2), r.currency, r.partner])],
    left: rows.filter((r) => r.changed || !r.details)
  };
}
// Everything typed must be a reference in this batch. A mistyped one would mark a partner as paid who was not.
export function notSentRefs(text: string, rows: BatchRow[]): { refs: string[]; wrong: string[] } {
  const typed = Array.from(new Set(text.toUpperCase().split(/[\s,;]+/).filter(Boolean)));
  const known = new Set(rows.map((r) => r.reference));
  return { refs: typed.filter((t) => known.has(t)), wrong: typed.filter((t) => !known.has(t)) };
}

export function waitingText(w: Batches['waiting'], s: Pick<ScaleSettings, 'min_payout' | 'payout_wait_days'>): string[] {
  const partners = (n: number) => `${n.toLocaleString()} partner${n === 1 ? '' : 's'}`;
  return [
    w.held > 0 && `${partners(w.held)} held by a check. Look under “Needs you”.`,
    w.changed > 0 && `${partners(w.changed)} changed their payout details in the last ${s.payout_wait_days} days. They are ready after that.`,
    w.no_details > 0 && `${partners(w.no_details)} did not say how to be paid. We remind them by email.`,
    w.small > 0 && `${partners(w.small)} owed less than ${money(s.min_payout)}. It is added to their next payout.`
  ].filter((x): x is string => Boolean(x));
}

// Said in the partner's own voice, and only what is true today
export function messages(kind: Kind, link: string): { title: string; text: string }[] {
  const what = 'ErpJoy keeps invoices, stock, staff and accounts in one place.';
  const free = 'You can start free with one user.';
  const paid = 'I am an ErpJoy partner, so I earn a commission if you become a paying customer.';
  if (kind === 'accountant') return [
    { title: 'To a client', text: `Hi, I would like your books to be easier for both of us. ${what} I can help you set it up. ${free} Here is my link: ${link}\n\n${paid}` },
    { title: 'To a client who uses spreadsheets', text: `Hi, we spend a lot of time each month on your spreadsheets. ${what} Shall I show you in 15 minutes? You can look first: ${link}\n\n${paid}` }
  ];
  return [
    { title: 'To an owner you know', text: `Hi, you told me you use a few different apps to run the business. ${what} ${free} Have a look: ${link}\n\n${paid}` },
    { title: 'To offer a demo', text: `Hi, can I show you something for 15 minutes this week? ${what} I will use your own trade as the example. ${link}\n\n${paid}` }
  ];
}
