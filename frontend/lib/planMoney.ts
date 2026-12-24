import { rpc } from './db';
import type { Env } from './platformAdmin';

// Card payments companies make for ErpJoy: refunds, credits and discount codes (migration 9500). Amounts are in cents.

export type NextPayment = { price_cents: number; discount_cents: number; credit_cents: number; total_cents: number; currency: string };
export type RefundStatus = 'waiting' | 'sent' | 'done' | 'failed';
export type PlanRefund = { id: string; amount_cents: number; status: RefundStatus; reason: string; error: string | null; approval_url: string | null; stopped_plan: boolean; by: string | null; at: string };
export type PlanCompany = {
  tenant_id: string; company: string; status: 'requested' | 'quoted' | 'active' | 'past_due' | 'cancelled'; amount_cents: number; currency: string;
  paid_through: string | null; credit_cents: number; next: NextPayment | null; code: string | null; payments_left: number | null;
};
export type PlanCharge = {
  invoice: string; tenant_id: string; company: string; status: 'pending' | 'paid' | 'failed'; error: string | null; at: string; currency: string | null;
  price_cents: number | null; discount_cents: number; credit_cents: number; total_cents: number | null; refundable_cents: number; refunds: PlanRefund[];
};
export type PlanCredit = { id: number; company: string; amount_cents: number; currency: string; kind: 'given' | 'taken_back' | 'used' | 'returned'; reason: string | null; by: string | null; at: string };
export type PlanPayments = { companies: PlanCompany[]; charges: PlanCharge[]; credits: PlanCredit[] };
export type PlanCode = {
  id: string; code: string; percent: number | null; amount_cents: number | null; currency: string | null; payments: number | null; last_day: string | null;
  max_companies: number | null; only_tenant: string | null; only_company: string | null; note: string | null; active: boolean; used: number; created_at: string;
};

const call = <T>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params, false);

export const planMoneyApi = {
  payments: (env: Env) => call<PlanPayments>('platform_plan_payments', { p_env: env }),
  // request: one id per open dialog, so trying again after a lost answer can't pay twice
  refund: (invoice: string, cents: number, reason: string, stopPlan: boolean, request: string) =>
    call<string>('platform_plan_refund', { p_invoice: invoice, p_amount_cents: cents, p_reason: reason, p_stop_plan: stopPlan, p_request: request }),
  credit: (tenant: string, cents: number, reason: string, request: string) =>
    call<number>('platform_plan_credit', { p_tenant: tenant, p_amount_cents: cents, p_reason: reason, p_request: request }),
  endDiscount: (tenant: string) => call('platform_plan_discount_end', { p_tenant: tenant }),
  codes: () => call<PlanCode[]>('platform_plan_codes'),
  saveCode: (id: string | null, p: Record<string, unknown>) => call<string>('platform_plan_code_save', { p_id: id, p })
};

export const planCash = (cents: number, currency: string): string => {
  try {
    return new Intl.NumberFormat(undefined, { style: 'currency', currency: currency.toUpperCase() }).format(cents / 100);
  } catch {
    return `${(cents / 100).toFixed(2)} ${currency.toUpperCase()}`;
  }
};
export const centsText = (cents: number): string => (cents / 100).toFixed(2);

// "49" or "49.50" to cents. A comma is refused, because 12,50 and 1,250 can't be told apart.
export function toCents(text: string): number | null {
  const match = /^(\d{1,7})(?:\.(\d{1,2}))?$/.exec(text.trim());
  return match ? Number(match[1]) * 100 + Number((match[2] || '').padEnd(2, '0')) : null;
}

type Problems = Record<string, string>;
const AMOUNT = 'Enter an amount like 49 or 49.50.';
const reasonProblem = (reason: string): Problems => (reason.trim().length < 3 || reason.trim().length > 300 ? { reason: 'Say why in 3 to 300 letters.' } : {});

export function refundProblems(v: { amount: string; reason: string }, charge: Pick<PlanCharge, 'refundable_cents' | 'currency'>): Problems {
  const cents = toCents(v.amount);
  const tooMuch = cents !== null && cents > charge.refundable_cents;
  const amount: Problems = !cents ? { amount: AMOUNT } : tooMuch ? { amount: `You can refund up to ${planCash(charge.refundable_cents, charge.currency || 'usd')}.` } : {};
  return { ...amount, ...reasonProblem(v.reason) };
}

export const CREDIT_MONTHS = 12;
export function creditProblems(v: { kind: string; amount: string; reason: string }, company: Pick<PlanCompany, 'amount_cents' | 'credit_cents' | 'currency'>): Problems {
  const cents = toCents(v.amount);
  const most = v.kind === 'take' ? company.credit_cents : company.amount_cents * CREDIT_MONTHS - company.credit_cents;
  const amount: Problems = !cents ? { amount: AMOUNT }
    : cents > most ? { amount: v.kind === 'take' ? `There is only ${planCash(most, company.currency)} credit to take back.` : `You can give up to ${planCash(Math.max(most, 0), company.currency)} more.` } : {};
  return { ...amount, ...reasonProblem(v.reason) };
}

export type CodeForm = { code: string; kind: 'percent' | 'amount'; value: string; currency: string; lasts: 'some' | 'every'; payments: string; last_day: string; max_companies: string; only_tenant: string; note: string };
export const EMPTY_CODE: CodeForm = { code: '', kind: 'percent', value: '', currency: 'USD', lasts: 'some', payments: '3', last_day: '', max_companies: '', only_tenant: '', note: '' };
const whole = (text: string, min: number, max: number) => /^\d+$/.test(text.trim()) && Number(text) >= min && Number(text) <= max;

const worthProblems = (v: CodeForm): Problems => {
  if (v.kind === 'percent') return whole(v.value, 1, 100) ? {} : { value: 'Enter a whole number from 1 to 100.' };
  return { ...((toCents(v.value) || 0) < 100 && { value: 'Enter an amount of at least 1.00.' }), ...(!/^[a-z]{3}$/i.test(v.currency.trim()) && { currency: 'Use 3 letters, like USD.' }) };
};

// today: yyyy-mm-dd. A code that was already made can only change its note, last day and number of companies.
export function planCodeProblems(v: CodeForm, today: string, made: boolean): Problems {
  const always: Problems = {
    ...(v.last_day && v.last_day < today && { last_day: 'Choose a day that has not passed.' }),
    ...(v.max_companies.trim() && !whole(v.max_companies, 1, 100000) && { max_companies: 'Enter a whole number, or leave it empty.' }),
    ...(v.note.trim().length > 300 && { note: 'Use 300 letters at most.' })
  };
  if (made) return always;
  const freeForever = v.kind === 'percent' && v.value.trim() === '100' && v.lasts === 'every';
  return {
    ...(!/^[A-Z0-9-]{4,30}$/i.test(v.code.trim()) && { code: 'Use 4 to 30 letters, numbers or dashes.' }),
    ...worthProblems(v),
    ...(v.lasts === 'some' && !whole(v.payments, 1, 36) && { payments: 'Enter a number from 1 to 36.' }),
    ...(freeForever && { lasts: 'Free for ever is an agreement: use Free by agreement in the billing check.' }),
    ...always
  };
}

export const codeToSave = (v: CodeForm): Record<string, unknown> => ({
  code: v.code.trim().toUpperCase(),
  ...(v.kind === 'percent' ? { percent: Number(v.value) } : { amount_cents: toCents(v.value), currency: v.currency.trim().toLowerCase() }),
  payments: v.lasts === 'some' ? Number(v.payments) : null,
  last_day: v.last_day || null, max_companies: v.max_companies.trim() || null, only_tenant: v.only_tenant || null, note: v.note.trim() || null
});

type Worth = { percent: number | null; amount_cents: number | null; currency: string | null };
export const codeWorth = (c: Worth): string => (c.percent ? `${c.percent}% off` : `${planCash(c.amount_cents || 0, c.currency || 'usd')} off`);
export const codeLasts = (payments: number | null): string => (payments === null ? 'every payment' : payments === 1 ? 'one payment' : `${payments} payments`);

export const codeLeft = (left: number | null): string => (left === null ? 'every payment' : `${left} more payment${left === 1 ? '' : 's'}`);

export type CodeState = 'on' | 'stopped' | 'ended' | 'full';
export function codeState(c: Pick<PlanCode, 'active' | 'last_day' | 'max_companies' | 'used'>, today: string): CodeState {
  if (!c.active) return 'stopped';
  if (c.last_day && c.last_day < today) return 'ended';
  return c.max_companies !== null && c.used >= c.max_companies ? 'full' : 'on';
}
export const CODE_STATE: Record<CodeState, { text: string; badge: string }> = {
  on: { text: 'On', badge: 'active' }, stopped: { text: 'Stopped', badge: 'rejected' }, ended: { text: 'Ended', badge: 'rejected' }, full: { text: 'Used up', badge: 'pending' }
};

export const REFUND_STATE: Record<RefundStatus, { text: string; badge: string }> = {
  waiting: { text: 'Waiting for Stripe', badge: 'pending' }, sent: { text: 'Sent to the bank', badge: 'pending' }, done: { text: 'Refunded', badge: 'done' }, failed: { text: 'Refund failed', badge: 'failed' }
};
// What a refund's row says. approval_url: Stripe holds the refund until a person approves it on that page (9501).
export function refundView(r: Pick<PlanRefund, 'status' | 'error' | 'approval_url'>): { text: string; badge: string; note: string | null; link: string | null } {
  if (r.status !== 'waiting') return { ...REFUND_STATE[r.status], note: r.error, link: null };
  if (r.approval_url && !r.error) return { text: 'Needs approval in Stripe', badge: 'pending', note: 'Nothing is refunded until someone approves it. Stripe cancels the request after about a day.', link: r.approval_url };
  return { ...REFUND_STATE.waiting, note: r.error && `Trying again. Last answer: ${r.error}`, link: r.approval_url };
}
export const CHARGE_STATE: Record<PlanCharge['status'], { text: string; badge: string }> = {
  pending: { text: 'Not finished', badge: 'pending' }, paid: { text: 'Paid', badge: 'paid' }, failed: { text: 'Declined', badge: 'failed' }
};
export const CREDIT_KIND: Record<PlanCredit['kind'], string> = { given: 'Given', taken_back: 'Taken back', used: 'Used for a payment', returned: 'Given back: payment cancelled' };

// "120.00 less 24.00 discount and 10.00 credit". Empty when nothing came off the price.
export function whatCameOff(p: { price_cents: number | null; discount_cents: number; credit_cents: number; currency: string | null }): string {
  if (!p.price_cents || !p.currency || (!p.discount_cents && !p.credit_cents)) return '';
  const cash = (cents: number) => planCash(cents, p.currency as string);
  const off = [p.discount_cents ? `${cash(p.discount_cents)} discount` : '', p.credit_cents ? `${cash(p.credit_cents)} credit` : ''].filter(Boolean);
  return `${cash(p.price_cents)} less ${off.join(' and ')}`;
}
