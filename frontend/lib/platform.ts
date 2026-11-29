import { rpc } from './db';

// Platform admin panel (supabase-migration-200). These calls work only for accounts on sysadmin.admins; the database
// answers "Not found" to everyone else. No company id is sent: they act across all companies.
const call = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params, false);

export type PlatformUser = {
  id: string; email: string; created_at: string; last_sign_in_at: string | null; confirmed: boolean; suspended: boolean;
  two_step: boolean; platform_admin: boolean; company_limit?: number | null; owned?: number; companies: { tenant_id: string; name: string; role: string; active: boolean }[];
};

export const platformApi = {
  isAdmin: () => call<boolean>('platform_admin_me'),
  // Read-only support view of one company (migration 483)
  supportStart: (tenant: string, reason: string, minutes: number) => call('platform_support_start', { p_tenant: tenant, p_reason: reason, p_minutes: minutes }),
  supportEnd: () => call('platform_support_end'),
  supportCurrent: () => call<{ id: string; tenant: string; company: string; reason: string; ends_at: string } | null>('platform_support_current'),
  // One-time sign-in link for the demo customer or supplier portal (QA test company only)
  demoPortalLink: (kind: 'customer' | 'supplier') => call<string>('platform_demo_portal_link', { p_kind: kind }),
  overview: () => call('platform_overview'),
  traction: () => call('platform_traction'),
  users: (query: string, limit = 50, offset = 0) => call<{ total: number; rows: PlatformUser[] }>('platform_users', { p_query: query || null, p_limit: limit, p_offset: offset }),
  companies: (query: string) => call<any[]>('platform_companies', { p_query: query || null }),
  admins: () => call<any[]>('platform_admins'),
  audit: () => call<any[]>('platform_audit', { p_limit: 200 }),
  suspendUser: (user: string, suspended: boolean, reason?: string) => call('platform_set_user_suspended', { p_user: user, p_suspended: suspended, p_reason: reason || null }),
  // How many companies one person may own (migration 3070); null puts them back on the default of 100
  setCompanyLimit: (user: string, limit: number | null, reason?: string) => call('platform_set_company_limit', { p_user: user, p_limit: limit, p_reason: reason || null }),
  signOutUser: (user: string) => call('platform_sign_out_user', { p_user: user }),
  setPassword: (user: string, password: string) => call('platform_set_user_password', { p_user: user, p_password: password }),
  setCompanyActive: (tenant: string, active: boolean, reason?: string) => call('platform_set_company_active', { p_tenant: tenant, p_active: active, p_reason: reason || null }),
  setMemberRole: (tenant: string, user: string, role: string) => call('platform_set_member_role', { p_tenant: tenant, p_user: user, p_role: role }),
  removeMember: (tenant: string, user: string) => call('platform_remove_member', { p_tenant: tenant, p_user: user }),
  addAdmin: (email: string) => call('platform_add_admin', { p_email: email }),
  removeAdmin: (user: string) => call('platform_remove_admin', { p_user: user })
};

// A random password the admin can read out or paste; never stored anywhere by the app
export const randomPassword = () => {
  const letters = 'abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ';
  const digits = '23456789';
  const pool = letters + digits;
  const bytes = new Uint32Array(16);
  crypto.getRandomValues(bytes);
  const chars = Array.from(bytes, (b) => pool[b % pool.length]);
  chars[0] = letters[bytes[0] % letters.length];
  chars[1] = digits[bytes[1] % digits.length];
  return chars.join('');
};
