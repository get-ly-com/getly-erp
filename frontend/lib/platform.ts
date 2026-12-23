import { rpc } from './db';
import type { SupportStatus } from './platformAdmin';

// Platform admin panel (supabase-migration-200). These calls work only for accounts on sysadmin.admins; the database
// answers "Not found" to everyone else. No company id is sent: they act across all companies.
const call = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params, false);

export type PlatformUser = {
  id: string; email: string; created_at: string; last_sign_in_at: string | null; confirmed: boolean; suspended: boolean;
  two_step: boolean; platform_admin: boolean; company_limit?: number | null; owned?: number; companies: { tenant_id: string; name: string; role: string; active: boolean }[];
};

export type SupportRequest = {
  id: string; tenant: string; company: string; reason: string; minutes: number; status: SupportStatus;
  created_at: string; decided_at: string | null; note: string | null; start_by: string | null;
};

export const platformApi = {
  isAdmin: () => call<boolean>('platform_admin_me'),
  // Read-only support view of one company. The company must approve first: ask, an owner or admin approves on their
  // Access page, then open the view within 24 hours. The old one-step platform_support_start always refuses now.
  supportRequest: (tenant: string, reason: string, minutes: number) => call<{ id: string; status: string }>('platform_support_request', { p_tenant: tenant, p_reason: reason, p_minutes: minutes }),
  supportRequests: () => call<SupportRequest[]>('platform_support_requests'),
  supportCancel: (request: string) => call('platform_support_cancel', { p_request: request }),
  supportBegin: (request: string) => call<{ id: string; tenant: string; ends_at: string }>('platform_support_begin', { p_request: request }),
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
  // The reset email goes from the browser to the person's own inbox; this writes it in the admin audit log
  noteReset: (user: string) => call('platform_note_password_reset', { p_user: user }),
  // Through the company lifecycle, because that is what the permission check reads. Marking the company alone locks nothing.
  suspendCompany: (tenant: string, reason: string) => call('platform_lifecycle_set', { p_tenant: tenant, p_state: 'suspended', p_reason: reason.trim() }),
  reactivateCompany: (tenant: string) => call('platform_lifecycle_set', { p_tenant: tenant, p_state: 'active', p_reason: 'Reactivated on the Companies tab' }),
  setMemberRole: (tenant: string, user: string, role: string) => call('platform_set_member_role', { p_tenant: tenant, p_user: user, p_role: role }),
  removeMember: (tenant: string, user: string) => call('platform_remove_member', { p_tenant: tenant, p_user: user }),
  addAdmin: (email: string) => call('platform_add_admin', { p_email: email }),
  removeAdmin: (user: string) => call('platform_remove_admin', { p_user: user })
};
