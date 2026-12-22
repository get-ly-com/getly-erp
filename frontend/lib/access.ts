import type { SupportStatus } from './platformAdmin';
import { currentTenantId, rpc } from './db';
import { getSupabase } from './supabase';

// Access Brain (supabase-migration-127). Every rule lives in the database; these are thin calls.
const call = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params);

export type Grant = { key: string; effect: 'allow' | 'deny'; scope: string; conditions?: Record<string, unknown> };
export type FieldRule = { module: string; field: string; mode: 'hide' | 'mask' | 'read' };
export type RoleDraft = {
  id?: string; name: string; description?: string; tier: string; inherits_from?: string | null;
  mfa_required?: boolean; grants: Grant[]; fields: FieldRule[];
};

export type WhoCan = {
  key: string; label: string | null; sensitive: boolean | null; allowed: number; total: number;
  people: { user_id: string; email: string | null; base_role: string; allowed: boolean; why: string; sources: string[]; scopes: string[] }[];
};

export type DeviceRule = {
  mode: 'off' | 'audit' | 'enforce';
  devices?: { email: string | null; browser: string | null; first_seen: string; last_seen: string; verified: boolean }[];
};

export type CountryRules = {
  countries: string[]; mode: 'audit' | 'enforce'; scope: 'all' | 'finance'; my_country?: string | null;
  events?: { day: string; email: string | null; country: string; outcome: 'blocked' | 'would_block'; hits: number }[];
};

export type SupportAsk = {
  id: string; who: string | null; reason: string; minutes: number; status: SupportStatus;
  created_at: string; decided_at: string | null; note: string | null; start_by: string | null;
};
export type SupportState = { requests: SupportAsk[]; active: { id: string; who: string | null; reason: string; started_at: string; ends_at: string } | null };

export const accessApi = {
  // ErpJoy support asks before looking inside. Owners and admins approve, refuse, or end a view that is running.
  support: () => call<SupportState>('support_requests_list'),
  supportDecide: (request: string, approve: boolean, note?: string) => call('support_request_decide', { p_request: request, p_approve: approve, p_note: note || null }),
  supportEnd: () => call('support_session_end'),
  overview: () => call('access_overview'),
  me: () => call('access_me'),
  can: (key: string) => call<boolean>('access_can', { p_key: key }),
  explain: (user: string, key: string) => call('access_explain', { p_user: user, p_key: key }),
  // Every person in the company against one permission, with the reason (migration 1606, read-only)
  whoCan: (key: string) => call<WhoCan>('access_who_can', { p_key: key }),
  viewAs: (user: string) => call<any[]>('access_view_as', { p_user: user }),
  saveRole: (role: RoleDraft) => call<string>('access_save_role', { p_role: role }),
  deleteRole: (id: string) => call('access_delete_role', { p_role: id }),
  assign: (user: string, role: string, until: string | null, remove = false) =>
    call('access_assign', { p_user: user, p_role: role, p_until: until || null, p_remove: remove }),
  override: (user: string, key: string, effect: 'allow' | 'deny' | null, reason?: string, expires?: string | null) =>
    call('access_set_override', { p_user: user, p_key: key, p_effect: effect, p_reason: reason || null, p_expires: expires || null }),
  savePolicy: (p: Record<string, unknown>) => call('access_save_policy', { p }),
  saveSod: (a: string, b: string, name: string, severity: string, mode: string, remove = false) =>
    call('access_save_sod', { p_a: a, p_b: b, p_name: name, p_severity: severity, p_mode: mode, p_remove: remove }),
  request: (key: string, hours: number, reason: string) => call('access_request', { p_key: key, p_hours: hours, p_reason: reason }),
  decide: (id: string, approve: boolean) => call('access_decide_request', { p_id: id, p_approve: approve }),
  delegate: (to: string, ends: string, reason: string) => call('access_delegate', { p_to: to, p_ends: ends, p_reason: reason || null }),
  revokeDelegation: (id: string) => call('access_revoke_delegation', { p_id: id }),
  breakGlass: (reason: string, minutes: number) => call('access_break_glass', { p_reason: reason, p_minutes: minutes }),
  closeBreakGlass: (id: string) => call('access_close_break_glass', { p_id: id }),
  // New-device rule (8621): off | audit | enforce; owner never blocked
  deviceRule: () => call<DeviceRule>('access_device_rule'),
  saveDeviceRule: (mode: DeviceRule['mode']) => call<DeviceRule>('access_device_rule_save', { p_mode: mode }),
  // Country rules (8622, applied live as 8620): audit first, owner only, never blocks the owner
  countryRules: () => call<CountryRules>('access_country_rules'),
  saveCountryRules: (countries: string[], mode: 'audit' | 'enforce', scope: 'all' | 'finance') =>
    call<CountryRules>('access_country_save', { p_countries: countries, p_mode: mode, p_scope: scope }),
  advisor: () => call<any[]>('access_advisor'),
  // AI draft from a server route (falls back to the built-in keyword draft there); checked against the real permission list
  suggest: async (title: string): Promise<RoleDraft & { ai?: boolean }> => {
    const [{ data }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
    const response = await fetch('/api/access/suggest-role', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
      body: JSON.stringify({ tenant, title })
    });
    const json = await response.json().catch(() => null);
    if (!response.ok) throw new Error(json?.error || 'Could not draft that role');
    return json;
  },
  org: () => call<{ units: { id: string; name: string; kind: 'branch' | 'team'; parent_id: string | null; members: string[] }[] }>('access_org'),
  saveUnit: (id: string | null, name: string, kind: 'branch' | 'team', parent: string | null) =>
    call<string>('access_org_save_unit', { p_id: id, p_name: name, p_kind: kind, p_parent: parent }),
  deleteUnit: (id: string) => call('access_org_delete_unit', { p_id: id }),
  setMembers: (unit: string, users: string[]) => call('access_org_set_members', { p_unit: unit, p_users: users }),
  apiKeys: () => call<any[]>('access_api_keys'),
  updateApiKey: (key: string, resources: string[], expires: string | null, revoke = false) =>
    call('access_api_key_update', { p_key: key, p_resources: resources, p_expires: expires || null, p_revoke: revoke }),
  installTemplate: (industry: string) => call<number>('access_install_template', { p_industry: industry }),
  // Supervisor, Customer desk, Operations, Billing and Staff, built from this company's own industry screens
  installIndustryRoles: () => call<number>('access_install_industry_roles'),
  // 8680: scope, due date, named reviewer and repeat
  startReview: (name: string, opts: { scope?: string; due?: string; reviewer?: string; repeat?: number } = {}) =>
    call('access_start_review', { p_name: name, p_scope: opts.scope || 'all', p_due: opts.due || null, p_reviewer: opts.reviewer || null, p_repeat: opts.repeat || null }),
  reviewMeta: () => call<any[]>('access_review_meta'),
  myReviews: () => call<any[]>('access_my_reviews'),
  reviewDecide: (review: string, user: string, decision: 'keep' | 'revoke') =>
    call('access_review_decide', { p_review: review, p_user: user, p_decision: decision })
};

export const TIERS = [
  ['super_admin', 'Super admin'], ['admin', 'Admin'], ['manager', 'Manager'],
  ['staff', 'Staff'], ['external', 'External'], ['agent', 'API / AI agent']
] as const;
export const SCOPES = ['own', 'team', 'branch', 'company', 'group'];
export const ACTIONS = ['view', 'create', 'edit', 'delete', 'approve', 'export', 'manage'];
