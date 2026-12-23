import { rpc } from './db';
import { getSupabase } from './supabase';

// Temporary access links (migration 8810): let someone into chosen parts of a company for a set time, without an
// account. The database checks the link on every request; nothing here is what keeps people out.

export type Area = { key: string; name: string };
export type LinkStatus = 'pending' | 'active' | 'paused' | 'revoked' | 'expired' | 'declined';
export type TempLink = {
  id: string; name: string; kind: 'staff' | 'customer' | 'other'; note: string | null; areas: string[]; level: 'view' | 'edit';
  has_pin: boolean; pin_locked: boolean; pin_blocked: boolean; status: LinkStatus; from_platform: boolean; created_at: string; ends_at: string;
  ended_at: string | null; end_reason: string | null; opens: number; last_seen_at: string | null; created_by: string | null;
  tenant?: string; company?: string;
};
export type Limits = { enabled: boolean; allow_edit: boolean; pin_required: boolean; free: boolean; max_days: number; max_links: number };
export type Overview = { limits: Limits; warning: string | null; areas: Area[]; links: TempLink[] };
export type Activity = { id: number; at: string; kind: string; area: string | null; what: string | null; ip: string | null; device: string | null; by: string | null };
export type Made = { token: string; link: TempLink };
export type Settings = {
  enabled: boolean; allow_edit: boolean; pin_required: boolean; max_days: number; max_links: number; free_max_days: number; free_max_links: number;
};
export type PlatformOverview = { settings: Settings; areas: Area[]; counts: { active: number; pending: number; opened_7d: number; no_pin: number }; links: TempLink[] };
export type GuestAccess = {
  name: string; level: 'view' | 'edit'; ends_at: string; now: string; problem: string | null; company: string; tenant: string; areas: Area[]; blocked: string | null;
};
export type NewLink = { name: string; kind: TempLink['kind']; areas: string[]; level: TempLink['level']; ends: string; pin: string; note: string };

export const companyApi = {
  overview: () => rpc<Overview>('public', 'temp_access_overview'),
  create: (v: NewLink) => rpc<Made>('public', 'temp_access_create',
    { p_name: v.name, p_kind: v.kind, p_areas: v.areas, p_level: v.level, p_ends: v.ends, p_pin: v.pin || null, p_note: v.note || null }),
  // ends null and pin null leave that setting alone; pin '' removes the PIN
  change: (id: string, ends: string | null, pin: string | null) => rpc('public', 'temp_access_change', { p_link: id, p_ends: ends, p_pin: pin }),
  revoke: (id: string) => rpc('public', 'temp_access_revoke', { p_link: id }),
  decide: (id: string, approve: boolean) => rpc('public', 'temp_access_decide', { p_link: id, p_approve: approve }),
  activity: (id: string, before: number | null, changes: boolean) => rpc<Activity[]>('public', 'temp_access_activity', { p_link: id, p_before: before, p_changes: changes })
};

const platform = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', `platform_temp_access_${name}`, params, false);
export const platformTempApi = {
  overview: (query: string, status: 'open' | 'all') => platform<PlatformOverview>('overview', { p_query: query || null, p_status: status }),
  request: (tenant: string, v: NewLink) => platform<Made>('request',
    { p_tenant: tenant, p_name: v.name, p_areas: v.areas, p_level: v.level, p_ends: v.ends, p_reason: v.note, p_pin: v.pin || null }),
  revoke: (id: string) => platform('revoke', { p_link: id }),
  activity: (id: string, before: number | null, changes: boolean) => platform<Activity[]>('activity', { p_link: id, p_before: before, p_changes: changes }),
  settings: (s: Settings) => platform('settings', {
    p_enabled: s.enabled, p_allow_edit: s.allow_edit, p_pin_required: s.pin_required, p_max_days: s.max_days, p_max_links: s.max_links,
    p_free_max_days: s.free_max_days, p_free_max_links: s.free_max_links
  })
};

// Some screens in one area read lists from another. Only a hint on the form: nothing is added by itself.
export const ALSO_USES: Record<string, string[]> = {
  manufacturing: ['inventory'], field: ['accounting'], subscriptions: ['accounting'], workforce: ['hr', 'projects'], inventory: ['accounting']
};

// The secret goes after '#', which browsers never send to a server
export const linkUrl = (token: string) => `${window.location.origin}/temp-access#${token}`;

// Whether this browser is signed in as a guest. Read from the signed token, so it needs no request.
export const guestSession = async (): Promise<boolean> => {
  const { data } = await getSupabase().auth.getSession();
  return Boolean((data.session?.user?.app_metadata as any)?.temp_access);
};

export const STATUS_LABEL: Record<LinkStatus, string> = {
  pending: 'Waiting for approval', active: 'Active', paused: 'Paused', revoked: 'Ended early', expired: 'Expired', declined: 'Turned down'
};
export const STATUS_TONE: Record<LinkStatus, string> = {
  pending: 'needs_approval', active: 'completed', paused: 'needs_approval', revoked: 'cancelled', expired: 'expired', declined: 'declined'
};
export const LEVEL_LABEL = { view: 'Look only', edit: 'Look and edit' } as const;

export const isOpen = (l: Pick<TempLink, 'status'>) => l.status === 'active' || l.status === 'pending' || l.status === 'paused';

export const when = (iso: string | null) =>
  iso ? new Date(iso).toLocaleString([], { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }) : 'Never';

// "2 days 3 h left", "14 min left"
export const timeLeft = (endsAt: string, now: number): string => {
  const mins = Math.ceil((new Date(endsAt).getTime() - now) / 60000);
  if (mins <= 0) return 'Ended';
  if (mins < 60) return `${mins} min left`;
  const hours = Math.floor(mins / 60);
  if (hours < 24) return `${hours} h${mins % 60 ? ` ${mins % 60} min` : ''} left`;
  const days = Math.floor(hours / 24);
  return `${days} day${days === 1 ? '' : 's'}${hours % 24 ? ` ${hours % 24} h` : ''} left`;
};

// A Date as the value of <input type="datetime-local">, in the person's own time
export const localInput = (d: Date) => new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 16);

export const deviceName = (agent: string | null): string => {
  if (!agent) return '';
  const browser = /Edg\//.test(agent) ? 'Edge' : /OPR\//.test(agent) ? 'Opera' : /Firefox\//.test(agent) ? 'Firefox' : /Chrome\//.test(agent) ? 'Chrome' : /Safari\//.test(agent) ? 'Safari' : 'Browser';
  const system = /iPhone|iPad/.test(agent) ? 'iOS' : /Android/.test(agent) ? 'Android' : /Windows/.test(agent) ? 'Windows' : /Mac OS/.test(agent) ? 'Mac' : /Linux/.test(agent) ? 'Linux' : '';
  return system ? `${browser} on ${system}` : browser;
};

const REFUSED: Record<string, string> = {
  'wrong PIN': 'Wrong PIN entered', expired: 'Tried to open after it expired', revoked: 'Tried to open after it was ended',
  pending: 'Tried to open before approval', declined: 'Tried to open after it was turned down'
};
const words = (s: string) => s.replace(/_/g, ' ').trim();

// One plain sentence for a line in the activity log
export type Over = '' | 'ended' | 'again' | 'lost';
// What a failed "is my link still on?" means. Ending a link also ends its sign-in, and the browser can notice that first:
// the question then goes out signed out and is refused with 42501, not PT403. Anything else is a hiccup: keep the page.
export const overFrom = (error: { code?: string; details?: string | null }): Over => {
  if (error.code === 'PT403') return error.details === 'signed_out' ? 'again' : 'ended';
  return error.code === '42501' || error.code === 'PGRST301' ? 'lost' : '';
};

export const describe = (a: Activity, areas: Area[]): string => {
  const area = areas.find((x) => x.key === a.area)?.name || a.area || '';
  switch (a.kind) {
    case 'created': return 'Link made';
    case 'approved': return 'Approved by the company';
    case 'declined': return 'Turned down by the company';
    case 'changed': return `Link changed: ${a.what}`;
    case 'opened': return 'Opened the link and signed in';
    case 'refused': return REFUSED[a.what || ''] || 'Tried to open, refused';
    case 'view': return `Looked at ${area}: ${words(a.what || '')}`;
    case 'change': {
      const table = /^(post|patch|put) (.+)$/.exec(a.what || '');
      return table ? `${table[1] === 'post' ? 'Added to' : 'Changed'} ${area}: ${words(table[2])}` : `Did in ${area}: ${words(a.what || '')}`;
    }
    case 'left': return 'Signed out';
    case 'ended': return a.what || 'Link ended';
    default: return a.kind;
  }
};
// The page that closes a visit: once the time has run out that is the reason, whatever a late request says
export const whyOver = (over: Over, timeUp: boolean): Over => (timeUp ? 'ended' : over);
