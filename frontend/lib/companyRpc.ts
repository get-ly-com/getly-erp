import { api, savedCompanyId } from './api';
import { getSupabase } from './supabase';

// The current company id, for calls that go straight to the database
export async function companyId(): Promise<string> {
  const saved = savedCompanyId();
  if (saved) return saved;
  const me = await api.get('/api/me');
  const id = me?.tenant?.id;
  if (!id) throw new Error('Create a company first');
  return id;
}

// Calls an integrations.* database function as the signed-in person, for the current company
export async function integrationsRpc<T = any>(name: string, args: Record<string, unknown> = {}): Promise<T> {
  const tenant = await companyId();
  const { data, error } = await getSupabase().schema('integrations').rpc(name, { p_tenant: tenant, ...args });
  if (error) throw new Error(error.message || 'That didn’t work');
  return data as T;
}

// Calls one of this site's own API routes with the session and company
export async function appRoute<T = any>(path: string, body: Record<string, unknown> = {}): Promise<T> {
  const tenant = await companyId();
  const { data } = await getSupabase().auth.getSession();
  const res = await fetch(path, {
    method: 'POST',
    headers: { Authorization: `Bearer ${data.session?.access_token || ''}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ ...body, tenant })
  });
  const payload = await res.json().catch(() => null);
  if (!res.ok) throw new Error(payload?.error || 'Something went wrong. Please try again.');
  return payload as T;
}
