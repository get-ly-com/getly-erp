import { rpc } from './db';
import type { Env } from './platformAdmin';

// Problems and the billing check (migrations 9300, 9310 and 9320). The database does the checking; here are the types,
// small tested helpers and thin calls.

// ------------------------------------------------------------------ The robot
export type StepState = 'ok' | 'failed' | 'skipped';
export type RobotStep = {
  step: string; name: string;
  last: { state: StepState; ms: number | null; detail: string | null; at: string } | null;
  day: { ok: number; failed: number; ms: number | null };
};
export type RobotAlert = { id: number; name: string; opened_at: string; closed_at: string | null; detail: string | null };
export type Robot = {
  set_up: boolean; is_on: boolean; every_minutes: number; email_alerts: boolean; running: boolean;
  steps: RobotStep[]; last_run: { state: 'ok' | 'failed'; at: string } | null; alerts: RobotAlert[];
};

const robotSetup = () => rpc<Robot>('public', 'platform_robot_setup', {
  p_api_url: (process.env.NEXT_PUBLIC_SUPABASE_URL || '').replace(/\/+$/, ''), p_anon_key: process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || ''
}, false);

// ------------------------------------------------------------------ The error inbox
export type ErrorList = 'open' | 'fixed' | 'ignored';
export type AppError = {
  id: string; kind: 'screen' | 'script' | 'server' | 'call'; message: string; page: string; place: string; status: ErrorList; came_back: boolean; note: string | null;
  first_seen: string; last_seen: string; times: number; companies: number; people: number;
  first_release: string | null; last_release: string | null; company_names: string[] | null;
};
export type AppErrors = { counts: Record<ErrorList, number>; rows: AppError[] };

// ------------------------------------------------------------------ The billing check
export type ProblemKind = 'pays_but_free' | 'charged_while_closed' | 'payment_late' | 'charge_stuck' | 'no_card' | 'contract_unpaid' | 'price_differs' | 'paid_plan_no_payment';
export type BillingProblem = { tenant_id: string; company: string; plan: string; problem: ProblemKind; serious: boolean; detail: string };
export type Agreement = { tenant_id: string; company: string; reason: string; until: string | null; set_at: string; ended: boolean };
export type BillingTruth = { checked: number; problems: BillingProblem[]; agreements: Agreement[] };

export const watchApi = {
  robot: () => rpc<Robot>('public', 'platform_robot', {}, false),
  robotSetup,
  robotRun: () => rpc<Robot>('public', 'platform_robot_run', {}, false),
  robotSave: (on: boolean, every: number, email: boolean) => rpc<Robot>('public', 'platform_robot_save', { p_on: on, p_every: every, p_email: email }, false),
  errors: (list: ErrorList, days: number) => rpc<AppErrors>('public', 'platform_app_errors', { p_status: list, p_days: days }, false),
  setError: (id: string, list: ErrorList, note: string) => rpc('public', 'platform_app_error_set', { p_id: id, p_status: list, p_note: note || null }, false),
  billing: (env: Env) => rpc<BillingTruth>('public', 'platform_billing_truth', { p_env: env }, false),
  // An empty reason ends the agreement
  agree: (tenant: string, reason: string, until: string) => rpc('public', 'platform_billing_agree', { p_tenant: tenant, p_reason: reason, p_until: until || null }, false),
  setPlan: (tenant: string, plan: 'free' | 'paid', reason: string) => rpc('public', 'platform_set_tenant_plan', { p_tenant: tenant, p_plan: plan, p_reason: reason }, false)
};

// ------------------------------------------------------------------ Wording
export const STEP_LABEL: Record<StepState, { text: string; badge: string }> = {
  ok: { text: 'Working', badge: 'approved' }, failed: { text: 'Not working', badge: 'rejected' }, skipped: { text: 'Not checked', badge: '' }
};

export const seconds = (ms: number | null | undefined): string => (ms == null ? '—' : ms < 950 ? 'under 1 second' : `${(ms / 1000).toFixed(1)} seconds`);

export function howLong(from: string, to: string | null, now = Date.now()): string {
  const minutes = Math.max(1, Math.round(((to ? Date.parse(to) : now) - Date.parse(from)) / 60_000));
  if (minutes < 90) return `${minutes} minute${minutes === 1 ? '' : 's'}`;
  const hours = Math.round(minutes / 60);
  return hours < 48 ? `${hours} hours` : `${Math.round(hours / 24)} days`;
}

export type Headline = { tone: 'danger' | 'warn' | 'note'; text: string };
// A check older than three turns means the robot itself has stopped, which must not look like good news
export function robotHeadline(r: Robot, now = Date.now()): Headline {
  const open = r.alerts.filter((x) => !x.closed_at);
  if (open.length) return { tone: 'danger', text: `Not working now: ${open.map((x) => x.name.toLowerCase()).join(', ')}.` };
  if (!r.is_on) return { tone: 'warn', text: 'The alarm is off, so nobody is told when something stops working.' };
  if (!r.last_run) return { tone: 'note', text: 'The first check is running. It takes about five minutes.' };
  const late = now - Date.parse(r.last_run.at) > (r.every_minutes * 3 + 10) * 60_000;
  if (late) return { tone: 'danger', text: `The last check was ${howLong(r.last_run.at, null, now)} ago. The robot has stopped, so problems would go unnoticed.` };
  if (r.last_run.state === 'failed') return { tone: 'warn', text: 'One step failed in the last check. It is being tried again. You get a message if it fails twice in a row.' };
  return { tone: 'note', text: `Everything worked in the last check, ${howLong(r.last_run.at, null, now)} ago.` };
}

export const everyProblem = (text: string): string | null => {
  const n = Number(text);
  return text.trim() && Number.isInteger(n) && n >= 5 && n <= 60 ? null : 'Enter a whole number from 5 to 60.';
};

export const ERROR_KIND: Record<AppError['kind'], string> = { screen: 'Page broke', script: 'Button or script failed', server: 'Server error', call: 'Database error' };

const some = (n: number, one: string, many: string) => `${n.toLocaleString('en')} ${n === 1 ? one : many}`;
export function reach(e: Pick<AppError, 'times' | 'companies' | 'people'>): string {
  const who = [e.companies ? some(e.companies, 'company', 'companies') : '', e.people ? some(e.people, 'person', 'people') : ''].filter(Boolean).join(', ');
  return `Seen ${some(e.times, 'time', 'times')}${who ? ` by ${who}` : ', signed out'}`;
}

export const PROBLEM: Record<ProblemKind, string> = {
  pays_but_free: 'Pays, but is on the free plan', charged_while_closed: 'Suspended, but still charged', payment_late: 'Payment is late', charge_stuck: 'A charge never finished',
  no_card: 'No saved card', contract_unpaid: 'Contract with no payment', price_differs: 'Contract and card price differ', paid_plan_no_payment: 'Paid plan, no payment'
};

// What an admin can do about it right here. The rest needs a look at Stripe or a call to the customer.
export type Fix = 'to_paid' | 'to_free' | 'agree';
export const FIXES: Record<ProblemKind, Fix[]> = {
  pays_but_free: ['to_paid'], paid_plan_no_payment: ['agree', 'to_free'], contract_unpaid: ['agree'],
  charged_while_closed: [], payment_late: [], charge_stuck: [], no_card: [], price_differs: []
};
export const NEXT_STEP: Partial<Record<ProblemKind, string>> = {
  charged_while_closed: 'Stop the subscription in Stripe, or open the company again under Company lifecycle.',
  payment_late: 'Ask the company to check its card under Setup, Plan & billing.',
  charge_stuck: 'Look this charge up in Stripe to see if it was paid.',
  no_card: 'Ask the company to add a card before the next charge.',
  price_differs: 'Decide which price is right, then change the contract or the subscription.'
};
