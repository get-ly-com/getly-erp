import { rpc } from './db';

// Feature releases, the early access group and API limits: platform admins only (admin + two-step sign-in,
// checked by the database on every call).
const call = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params, false);

export type Rollout = 'off' | 'cohort' | 'percent' | 'all';
export const ROLLOUT_LABEL: Record<Rollout, string> = {
  off: 'Off for everyone',
  cohort: 'Early access only',
  percent: 'A share of companies',
  all: 'Everyone'
};
export const ROLLOUT_HELP: Record<Rollout, string> = {
  off: 'Nobody gets it, even companies switched on one by one. Use this to stop a feature straight away.',
  cohort: 'Companies you switched on one by one, plus the early-access group.',
  percent: 'Early access and switched-on companies, plus this share of all other companies. The same companies stay in as you raise it.',
  all: 'Every company, except any you switched off one by one.'
};

export type FlagReach = { companies_on: number; companies_total: number };
export type Flag = {
  key: string; title: string; description: string; rollout: Rollout; percent: number; fallback: boolean; early_access: boolean;
  updated_at: string; overrides_on: number; overrides_off: number; reach: FlagReach;
};
export type FlagList = { early_access_members: number; flags: Flag[] };
export type FlagOverride = { tenant_id: string; company: string; enabled: boolean; reason: string | null; set_at: string };
export type FlagHistory = { at: string; action: string; by: string | null; company: string | null; detail: Record<string, any> };
export type FlagDetail = { overrides: FlagOverride[]; history: FlagHistory[] };
export type CompanyHit = { tenant_id: string; company: string; active: boolean };
export type EarlyMember = { tenant_id: string; company: string; joined_at: string; added_by: 'company' | 'founder'; note: string | null };
export type FlagForm = { key: string; title: string; description: string; rollout: Rollout; percent: string; fallback: boolean; earlyAccess: boolean; reason: string };
export const EMPTY_FLAG: FlagForm = { key: '', title: '', description: '', rollout: 'off', percent: '10', fallback: false, earlyAccess: true, reason: '' };

const FLAG_KEY = /^[a-z][a-z0-9_]*(\.[a-z0-9_]+)*$/;

export function flagToForm(f: Flag | null): FlagForm {
  if (!f) return { ...EMPTY_FLAG };
  return { key: f.key, title: f.title, description: f.description, rollout: f.rollout, percent: String(f.percent || 10),
    fallback: f.fallback, earlyAccess: f.early_access, reason: '' };
}

// Problems with the form before anything is sent; null when it is fine
export function flagProblems(f: FlagForm): Record<string, string> | null {
  const out: Record<string, string> = {};
  const key = f.key.trim().toLowerCase();
  if (!FLAG_KEY.test(key) || key.length < 3 || key.length > 60) out.key = 'Use 3 to 60 lower-case letters, digits, _ and dots, like sales.quote_builder.';
  const title = f.title.trim();
  if (title.length < 3 || title.length > 80) out.title = 'Give it a title of 3 to 80 characters.';
  if (f.description.length > 600) out.description = '600 characters at most.';
  if (f.rollout === 'percent') {
    const p = Number(f.percent);
    if (!/^\d{1,2}$/.test(f.percent.trim()) || p < 1 || p > 99) out.percent = 'Pick 1 to 99. For 100, choose Everyone.';
  }
  if (f.reason.length > 300) out.reason = '300 characters at most.';
  return Object.keys(out).length ? out : null;
}

export function flagParams(f: FlagForm) {
  return {
    p_key: f.key.trim().toLowerCase(), p_title: f.title.trim(), p_description: f.description.trim(), p_rollout: f.rollout,
    p_percent: f.rollout === 'percent' ? Number(f.percent) : 0, p_fallback: f.fallback, p_early_access: f.earlyAccess,
    p_reason: f.reason.trim() || null
  };
}

// "12 of 1,489 companies": counts, never a made-up share
export function reachLine(r: FlagReach): string {
  const n = (v: number) => v.toLocaleString('en-GB');
  return `${n(r.companies_on)} of ${n(r.companies_total)} ${r.companies_total === 1 ? 'company' : 'companies'}`;
}

export function rolloutLine(f: Pick<Flag, 'rollout' | 'percent'>): string {
  return f.rollout === 'percent' ? `${f.percent}% of companies, plus early access` : ROLLOUT_LABEL[f.rollout];
}

const ACTION_LABEL: Record<string, string> = {
  feature_flag_added: 'Feature added', feature_flag_changed: 'Feature changed', feature_flag_company_set: 'Company switched',
  feature_flag_company_cleared: 'Company back to the rule'
};

// One history row in words: "Feature changed: Early access only → Everyone (reason)"
export function historyLine(h: FlagHistory): string {
  const label = ACTION_LABEL[h.action] || h.action;
  const d = h.detail || {};
  let what = '';
  if (h.action === 'feature_flag_added' || h.action === 'feature_flag_changed') {
    const after = d.after ? rolloutLine({ rollout: d.after.rollout, percent: d.after.percent }) : '';
    const before = d.before ? rolloutLine({ rollout: d.before.rollout, percent: d.before.percent }) : '';
    what = before && before !== after ? `${before} → ${after}` : after;
  } else if (h.action === 'feature_flag_company_set') {
    what = `${h.company || 'a company'} ${d.after ? 'on' : 'off'}`;
  } else if (h.action === 'feature_flag_company_cleared') {
    what = h.company || 'a company';
  }
  return `${label}${what ? `: ${what}` : ''}${d.reason ? ` (${d.reason})` : ''}`;
}

export type LimitRow = {
  tenant_id: string; company: string; per_minute: number | null; writes_per_minute: number | null;
  free_reads: number | null; free_writes: number | null; note: string | null; updated_at: string;
};
export type BusyRow = { tenant_id: string; company: string; calls_24h: number; limit_hits_24h: number; refused_24h: number; per_minute: number };
export type PlatformLimits = { standard: { per_minute: number; writes_per_minute: number }; companies: LimitRow[]; busiest: BusyRow[] };

export function limitFormProblems(perMinute: string, writesPerMinute: string): Record<string, string> | null {
  const out: Record<string, string> = {};
  const check = (v: string, max: number) => !v.trim() || (/^\d{1,5}$/.test(v.trim()) && Number(v) >= 1 && Number(v) <= max);
  if (!check(perMinute, 60000)) out.perMinute = 'Pick 1 to 60,000, or leave it empty for the standard limit.';
  if (!check(writesPerMinute, 6000)) out.writesPerMinute = 'Pick 1 to 6,000, or leave it empty for the standard limit.';
  return Object.keys(out).length ? out : null;
}

// Automatic stop (migration 8950): what the app counted in the last 24 hours, and when a release was stopped
export type FlagStop = { at: string; rollout: Rollout; percent: number; people: number; failed: number; companies: number; message: string | null };
export type FlagHealth = { stop_percent: number | null; stop_people: number; people: number; failed: number; stops: FlagStop[] };

export const healthLine = (h: FlagHealth): string => h.people === 0 ? 'Nobody has opened it in the last 24 hours.'
  : `${h.people} ${h.people === 1 ? 'person' : 'people'} opened it in the last 24 hours, ${h.failed || 'none'} had an error.`;
export const stopRuleLine = (h: FlagHealth): string => h.stop_percent == null ? 'It does not stop by itself.'
  : `Stops by itself when ${h.stop_percent}% of at least ${h.stop_people} people have an error, in two or more companies.`;
export function stopProblems(percent: string, people: string): Record<string, string> | null {
  const e: Record<string, string> = {};
  if (percent.trim() && !(/^\d{1,3}$/.test(percent.trim()) && Number(percent) >= 1 && Number(percent) <= 100)) e.percent = 'Enter 1 to 100, or leave it blank to turn this off.';
  if (!/^\d{1,4}$/.test(people.trim()) || Number(people) < 3 || Number(people) > 1000) e.people = 'Enter 3 to 1,000.';
  return Object.keys(e).length ? e : null;
}

export const featuresApi = {
  health: () => call<Record<string, FlagHealth>>('platform_flag_health'),
  saveStop: (key: string, percent: number | null, people: number) => call('platform_flag_stop_save', { p_key: key, p_percent: percent, p_people: people }),
  list: () => call<FlagList>('platform_flags'),
  detail: (key: string) => call<FlagDetail>('platform_flag_detail', { p_key: key }),
  save: (f: FlagForm) => call<{ key: string; created: boolean; reach: FlagReach }>('platform_flag_save', flagParams(f)),
  setCompany: (key: string, tenant: string, enabled: boolean | null, reason: string | null) =>
    call<{ on_now: boolean }>('platform_flag_company', { p_key: key, p_tenant: tenant, p_enabled: enabled, p_reason: reason }),
  earlyMembers: () => call<EarlyMember[]>('platform_early_access'),
  setEarlyMember: (tenant: string, member: boolean, note: string | null) =>
    call<{ member: boolean; changed: boolean }>('platform_early_access_set', { p_tenant: tenant, p_member: member, p_note: note }),
  findCompany: (q: string) => call<CompanyHit[]>('platform_flag_find_company', { p_q: q }),
  limits: () => call<PlatformLimits>('platform_api_limits'),
  setLimit: (tenant: string, perMinute: string, writesPerMinute: string, note: string) =>
    call('platform_api_limit_set', {
      p_tenant: tenant, p_per_minute: perMinute.trim() ? Number(perMinute) : null,
      p_writes_per_minute: writesPerMinute.trim() ? Number(writesPerMinute) : null, p_note: note.trim() || null
    })
};
