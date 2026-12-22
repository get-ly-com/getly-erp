import { rpc } from './db';

// Keys that let another system create and manage companies (migration 9060). A key only reaches companies it made.
const call = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params, false);

export type Scope = 'read' | 'create' | 'plan' | 'status' | 'space';
export type ApiKey = {
  id: string; name: string; key_start: string; scopes: Scope[]; environment: 'live' | 'test'; max_companies: number; companies: number;
  created_at: string; last_used_at: string | null; revoked_at: string | null; working: boolean;
  calls: { at: string; action: string; status: number; company: string | null }[];
};
export type KeyForm = { name: string; scopes: Scope[]; environment: 'live' | 'test'; max: string };
export const SCOPE_LABEL: Record<Scope, string> = {
  read: 'See the companies it made', create: 'Create companies', plan: 'Change their plan', status: 'Suspend and reopen them', space: 'Change their file space'
};
export const NEW_KEY: KeyForm = { name: '', scopes: ['read', 'create'], environment: 'test', max: '10' };

export function keyProblems(f: KeyForm): Record<string, string> | null {
  const e: Record<string, string> = {};
  if (f.name.trim().length < 2 || f.name.trim().length > 80) e.name = 'Give it a name, like the partner who will use it.';
  if (!f.scopes.length) e.scopes = 'Choose at least one.';
  if (!/^\d{1,5}$/.test(f.max.trim()) || Number(f.max) < 1 || Number(f.max) > 10000) e.max = 'Enter 1 to 10,000.';
  return Object.keys(e).length ? e : null;
}

export const keyState = (k: ApiKey) => k.revoked_at ? { label: 'Stopped', pill: 'archived' } : k.working ? { label: 'Working', pill: 'active' } : { label: 'Not working: its maker is no longer an admin', pill: 'rejected' };

export const companyApiAdmin = {
  list: () => call<ApiKey[]>('platform_api_clients'),
  create: (f: KeyForm) => call<{ id: string; key: string }>('platform_api_client_create', { p_name: f.name.trim(), p_scopes: f.scopes, p_env: f.environment, p_max: Number(f.max) }),
  revoke: (id: string) => call('platform_api_client_revoke', { p_id: id })
};
