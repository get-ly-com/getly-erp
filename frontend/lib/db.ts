import { ApiError, savedCompanyId, api } from './api';
import { getSupabase } from './supabase';

// Calls a database function as the signed-in user, for apps whose rules all live in the
// database (Documents, Field service, Subscriptions, Team chat, Workforce, Manufacturing, IoT).
// Each function checks membership and roles itself, so this is as strict as the gateway.
//   const jobs = await rpc('field', 'list_jobs', { p_status: null });
// p_tenant (the open company) is added for you; pass { p_tenant: undefined } is not needed.

let tenant: Promise<string> | null = null;

export const currentTenantId = async (): Promise<string> => {
  const saved = savedCompanyId();
  if (saved) return saved;
  if (!tenant) {
    tenant = api.get('/api/me').then((me: any) => me?.tenant?.id || '').catch((err) => {
      tenant = null;
      throw err;
    });
  }
  return tenant;
};

const friendly = (error: any) => {
  const code = error?.code || '';
  if (code === 'P0001') return new ApiError(error.message, 400);
  if (code === '42501') return new ApiError('You don’t have access to that', 403);
  if (code === '22P02') return new ApiError('Not found', 404);
  if (code === '23505') return new ApiError('That is already used', 409);
  if (code === '23503') return new ApiError('This is in use, so it can’t be deleted', 409);
  if (code === 'PGRST202') return new ApiError('This part of the app isn’t switched on yet', 501);
  return new ApiError(error?.message || 'That didn’t work. Please try again.', 400);
};

// withTenant false is for the few functions that take no p_tenant
export async function rpc<T = any>(schema: string, name: string, params: Record<string, unknown> = {}, withTenant = true): Promise<T> {
  const args = withTenant ? { p_tenant: await currentTenantId(), ...params } : params;
  const { data, error } = await getSupabase().schema(schema).rpc(name, args);
  if (error) throw friendly(error);
  return (data ?? { success: true }) as T;
}

// Reads rows the user may see (tables are protected by row level security)
export async function rows<T = any>(schema: string, table: string, build?: (query: any) => any): Promise<T[]> {
  const base = getSupabase().schema(schema).from(table).select('*').eq('tenant_id', await currentTenantId());
  const { data, error } = await (build ? build(base) : base);
  if (error) throw friendly(error);
  return (data || []) as T[];
}
