import { rpc } from './db';

// Abuse Shield (migrations 9330 and 9340): daily email limits, the name check, the risk score and pausing a company's email.
// The database makes every decision; here are the types, small tested helpers and thin calls.

export type Signal = { points: number; text: string };
export type ShieldCompany = {
  id: string; name: string; plan: string; created_at: string; paused: boolean; why: 'name' | 'score' | 'admin' | null; note: string | null;
  score: number; signals: Signal[]; own_limit: number | null; limit: number; sent: number; auto: number; held: number;
  allowed_until: string | null; changed_at: string | null; lifecycle: string;
};
export type ShieldSettings = {
  free_new: number; free_daily: number; paid_new: number; paid_daily: number; new_days: number; pause_score: number;
  auto_pause: boolean; name_check: boolean; throwaway_check: boolean; human_check: boolean;
};
export type Shield = { settings: ShieldSettings; totals: { sent: number; held: number; paused: number }; companies: ShieldCompany[] };

export const shieldApi = {
  load: (env: 'live' | 'test') => rpc<Shield>('public', 'platform_shield', { p_env: env }, false),
  allow: (id: string) => rpc('public', 'platform_shield_set', { p_tenant: id, p_action: 'allow' }, false),
  pause: (id: string, note: string) => rpc('public', 'platform_shield_set', { p_tenant: id, p_action: 'pause', p_note: note }, false),
  limit: (id: string, limit: number | null) => rpc('public', 'platform_shield_set', { p_tenant: id, p_action: 'limit', p_limit: limit }, false),
  save: (s: Partial<ShieldSettings>) => rpc('public', 'platform_shield_save', { p: s }, false)
};

export const WHY: Record<'name' | 'score' | 'admin', string> = { name: 'Name needs your approval', score: 'Risk score too high', admin: 'Paused by you' };

export const NUMBERS = [
  { key: 'free_new', label: 'Free, new company', max: 100000 },
  { key: 'free_daily', label: 'Free', max: 100000 },
  { key: 'paid_new', label: 'Paid, new company', max: 100000 },
  { key: 'paid_daily', label: 'Paid', max: 100000 },
  { key: 'new_days', label: 'Days a company counts as new', min: 0, max: 365 },
  { key: 'pause_score', label: 'Pause at this risk score', min: 10, max: 200 }
] as const;
export type NumberKey = typeof NUMBERS[number]['key'];

const whole = (text: string, min: number, max: number): number | null => {
  const n = Number(text);
  return text.trim() && Number.isInteger(n) && n >= min && n <= max ? n : null;
};

// The same rules the database checks, so a mistake shows next to its field
export function settingProblems(v: Record<NumberKey, string>): Partial<Record<NumberKey, string>> | null {
  const problems: Partial<Record<NumberKey, string>> = {};
  for (const f of NUMBERS) {
    const min = 'min' in f ? f.min : 1;
    if (whole(v[f.key], min, f.max) === null) problems[f.key] = `Enter a whole number from ${min} to ${f.max.toLocaleString('en')}.`;
  }
  if (!problems.free_new && !problems.free_daily && Number(v.free_new) > Number(v.free_daily)) problems.free_new = 'New companies can’t have more than the usual limit.';
  if (!problems.paid_new && !problems.paid_daily && Number(v.paid_new) > Number(v.paid_daily)) problems.paid_new = 'New companies can’t have more than the usual limit.';
  return Object.keys(problems).length ? problems : null;
}

// Empty means "use the usual limit"
export const limitProblem = (text: string): string | null =>
  !text.trim() || whole(text, 0, 100000) !== null ? null : 'Enter a whole number from 0 to 100,000, or leave it empty.';

// ------------------------------------------------------------------ What the company's own people see
export type SendingStatus = { state: 'ok' | 'full' | 'paused'; name?: boolean; limit?: number | null };

export function sendingMessage(s: SendingStatus | null): { title: string; text: string } | null {
  if (!s || s.state === 'ok') return null;
  if (s.state === 'full' && !s.limit) return {
    title: 'Email is switched off for this company',
    text: 'Practice companies don’t send email. If this is your real company, write to support@erpjoy.com.'
  };
  if (s.state === 'full') return {
    title: 'Today’s email limit is reached',
    text: `Your company can send ${Number(s.limit || 0).toLocaleString('en')} emails a day. Waiting invoices, reminders and campaigns go out tomorrow. Contracts, signing requests and messages are not sent today, so copy their link and send it yourself, or ask support@erpjoy.com for a higher limit.`
  };
  return {
    title: 'Your emails are waiting',
    text: s.name
      ? 'We check company names that look like a bank, a big brand or ErpJoy before their emails go out. Waiting invoices, reminders and campaigns go out once we are done. Contracts, signing requests and messages are not sent, so send those again later. To speed it up, write to support@erpjoy.com.'
      : 'We are checking your company’s email before more goes out. Waiting invoices, reminders and campaigns go out once we are done. Contracts, signing requests and messages are not sent, so send those again later. Your data is safe. Questions? Write to support@erpjoy.com.'
  };
}
