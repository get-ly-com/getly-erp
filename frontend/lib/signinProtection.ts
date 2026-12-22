import { rpc } from './db';

// Sign-in protection (migration 8766). Every rule lives in the database; these are thin calls and wording.
export type LockoutRules = { max_tries: number; lock_minutes: number; max_lockouts: number; long_lock_minutes: number; reset_max: number };
export type SigninBlock = {
  id: string; kind: 'address' | 'person'; address: string | null; email: string | null; reason: string;
  ends_at: string | null; created_at: string; created_by: string | null; can_remove: boolean;
};
export type LoginLock = {
  id: string; email: string; address: string | null; tries: number; long_lock: boolean; started_at: string; ends_at: string;
  released_at: string | null; released_by: string | null; active: boolean;
};
export type SigninProtection = {
  my_role: 'owner' | 'admin'; my_id: string; my_ip: string | null; rules: LockoutRules;
  members: { user_id: string; email: string; role: string }[]; blocks: SigninBlock[]; locks: LoginLock[];
};

// The rest of the screen (migration 8767, and one sign-in at a time from 8766)
export type EndDate = { user_id: string; email: string; role: string; ends_at: string };
export type BlockedEmail = { id: string; pattern: string; reason: string; created_at: string; created_by: string | null };
export type SigninAlerts = { after_lockouts: number | null; new_address: boolean; send_to: string | null; known: string[] };
export type SigninMore = { single_session: boolean; alerts: SigninAlerts; end_dates: EndDate[]; emails: BlockedEmail[] };

export const signinApi = {
  load: () => rpc<SigninProtection>('public', 'signin_protection'),
  saveRules: (r: LockoutRules) => rpc('public', 'signin_protection_save', {
    p_max_tries: r.max_tries, p_lock_minutes: r.lock_minutes, p_max_lockouts: r.max_lockouts,
    p_long_lock_minutes: r.long_lock_minutes, p_reset_max: r.reset_max
  }),
  addBlock: (b: { kind: 'address' | 'person'; address?: string; user?: string; reason: string; ends: string | null }) =>
    rpc('public', 'signin_block_add', {
      p_kind: b.kind, p_address: b.address?.trim() || null, p_user: b.user || null, p_reason: b.reason.trim(), p_ends: b.ends
    }),
  removeBlock: (id: string) => rpc('public', 'signin_block_remove', { p_id: id }),
  unlock: (id: string) => rpc('public', 'signin_unlock', { p_id: id }),
  more: () => rpc<SigninMore>('public', 'signin_protection_more'),
  saveSingle: (on: boolean) => rpc('public', 'signin_session_save', { p_single: on }),
  saveEndDate: (user: string, ends: string | null) => rpc('public', 'signin_expiry_save', { p_user: user, p_ends: ends }),
  blockEmail: (pattern: string, reason: string) => rpc('public', 'signin_email_block_add', { p_pattern: pattern.trim(), p_reason: reason.trim() }),
  unblockEmail: (id: string) => rpc('public', 'signin_email_block_remove', { p_id: id }),
  saveAlerts: (a: SigninAlerts) => rpc('public', 'signin_alerts_save', {
    p_after_lockouts: a.after_lockouts, p_new_address: a.new_address, p_known: a.known, p_send_to: a.send_to
  })
};

const plural = (n: number, word: string) => `${n} ${word}${n === 1 ? '' : 's'}`;

// 90 -> "1 hour 30 minutes", 1440 -> "1 day"
export function minutesText(total: number): string {
  const m = Math.max(0, Math.round(total));
  if (m === 0) return '0 minutes';
  const parts = [[Math.floor(m / 1440), 'day'], [Math.floor((m % 1440) / 60), 'hour'], [m % 60, 'minute']] as const;
  return parts.filter(([n]) => n > 0).map(([n, word]) => plural(n, word)).join(' ');
}

// The last minute of the chosen day where the person is, or null for no end
export const endOfDay = (day: string): string | null => {
  if (!day) return null;
  const d = new Date(`${day}T23:59:00`);
  return Number.isNaN(d.getTime()) ? null : d.toISOString();
};

// "203.0.113.7, 198.51.100.0/24" (commas, spaces or new lines) -> a list without repeats
export const addressList = (text: string): string[] => Array.from(new Set(text.split(/[\s,;]+/).filter(Boolean)));

// Owners can never be blocked, nobody blocks themselves, and only an owner blocks an admin
export const blockable = (p: Pick<SigninProtection, 'members' | 'my_id' | 'my_role'>) =>
  p.members.filter((m) => m.user_id !== p.my_id && m.role !== 'owner' && (m.role !== 'admin' || p.my_role === 'owner'));
