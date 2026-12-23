import { ApiError, savedCompanyId, api } from './api';
import { reportDatabaseAnswer } from './errorReport';
import { applyFieldRules } from './fieldRules';
import { getSupabase } from './supabase';

// Calls a database function as the signed-in user, for apps whose rules all live in the
// database (Documents, Field service, Subscriptions, Team chat, Workforce, Manufacturing, IoT).
// Each function checks membership and roles itself, so this is as strict as the gateway.
//   const jobs = await rpc('field', 'list_jobs', { p_status: null });
// p_tenant (the open company) is added for you; pass { p_tenant: undefined } is not needed.

let tenant: Promise<string> | null = null;
let companyId: Promise<number> | null = null;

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

// Get the user's company_id (BIGINT) from user_roles or localStorage
// NOTE: Must be called from client-side only (useEffect, event handlers, etc)
export const currentCompanyId = async (): Promise<number> => {
  // Client-side check
  if (typeof window === 'undefined') {
    // Should never be called on server-side, but return fallback
    return 0;
  }

  // Check localStorage first
  const saved = localStorage.getItem('selected_company_id');
  if (saved) return parseInt(saved, 10);

  // Query user_roles if not in localStorage
  if (!companyId) {
    companyId = (async () => {
      try {
        const { data, error } = await getSupabase()
          .from('user_roles')
          .select('company_id')
          .eq('is_active', true)
          .limit(1);

        if (error) throw error;
        if (data?.[0]?.company_id) {
          return data[0].company_id;
        }
        throw new Error('No active company found for user');
      } catch (err) {
        companyId = null;
        throw err;
      }
    })();
  }
  return await companyId;
};

// A refusal from the Access layer ("Your access does not include crm.delete") is reported once so it shows in
// the Access log. Fire and forget: reporting must never break or slow the screen.
const reportDenied = (error: any) => {
  const key = /does not include ([a-z_]+\.[a-z_]+)/.exec(String(error?.message || ''))?.[1];
  if (!key) return;
  currentTenantId()
    .then((tenantId) => tenantId && getSupabase().schema('public').rpc('access_log_denied', { p_tenant: tenantId, p_key: key }))
    .catch(() => undefined);
};

// where: the function or table that was asked, for the error inbox
const friendly = (error: any, where: string) => {
  const code = error?.code || '';
  reportDatabaseAnswer(error, where);
  if (code === '42501') reportDenied(error);
  if (code === 'P0001') return new ApiError(error.message, 400);
  if (code === '42501') return new ApiError(/does not include|is blocked|blocked list/.test(String(error?.message || '')) ? error.message : 'You don’t have access to that', 403);
  if (code === '25006') return new ApiError('You can look but not change things here', 403);
  if (code === '22P02') return new ApiError('Not found', 404);
  if (code === '23505') return new ApiError('That is already used', 409);
  if (code === '23503') return new ApiError('This is in use, so it can’t be deleted', 409);
  if (code === 'PGRST202' || code === 'PGRST205') return new ApiError('This part of the app isn’t switched on yet', 501);
  return new ApiError(error?.message || 'That didn’t work. Please try again.', 400);
};

// Like rpc(), but a function that returns nothing gives null instead of { success: true }.
// Use it for lookups where "nothing found" is a normal answer (rpc() keeps the placeholder because some
// screens treat a truthy result from a void function as "it worked").
export async function rpcMaybe<T = any>(schema: string, name: string, params: Record<string, unknown> = {}, withTenant = true): Promise<T | null> {
  const tenantId = withTenant ? await currentTenantId() : '';
  const args = withTenant ? { p_tenant: tenantId, ...params } : params;
  const { data, error } = await getSupabase().schema(schema).rpc(name, args);
  if (error) throw friendly(error, `${schema}.${name}`);
  if (data === null || data === undefined) return null;
  return (await applyFieldRules(schema, tenantId, data)) as T;
}

// withTenant false is for the few functions that take no p_tenant
export async function rpc<T = any>(schema: string, name: string, params: Record<string, unknown> = {}, withTenant = true): Promise<T> {
  const tenantId = withTenant ? await currentTenantId() : '';
  const args = withTenant ? { p_tenant: tenantId, ...params } : params;
  const { data, error } = await getSupabase().schema(schema).rpc(name, args);
  if (error) throw friendly(error, `${schema}.${name}`);
  return (await applyFieldRules(schema, tenantId, data ?? { success: true })) as T;
}

// Reads rows the user may see (tables are protected by row level security)
export async function rows<T = any>(schema: string, table: string, build?: (query: any) => any): Promise<T[]> {
  const tenantId = await currentTenantId();
  const base = getSupabase().schema(schema).from(table).select('*').eq('tenant_id', tenantId);
  const { data, error } = await (build ? build(base) : base);
  if (error) throw friendly(error, `${schema}.${table}`);
  return (await applyFieldRules(schema, tenantId, data || [])) as T[];
}
