import { seedAlerts } from '@/components/NotificationBell';
import { api, setBaseCurrency } from './api';
import { seedFieldRules } from './fieldRules';
import { seedSetup } from './setup';
import { getSupabase } from './supabase';
import { guestSession } from './tempAccess';

// Everything the shell needs to open, in one call straight to the database (core.boot,
// migration 159): who is signed in, their companies and role, the base currency, their access
// and field rules, the setup checklist and their alerts. Before, this was 11+ requests, most
// going browser -> Vercel -> Railway -> Supabase.
//
// The database picks the company: the one asked for if it is one of the person's own,
// otherwise their first, exactly as the gateway's /api/me does.

type Company = { id: string; name: string; role: string };
export type BootMe = { user: { id?: string; email: string }; tenant: Company | null; tenants: Company[] };

const viaGateway = async (asked: string): Promise<BootMe> => {
  const [account, early] = await Promise.all([
    api.get('/api/me'),
    asked ? api.get('/api/accounting/currencies').catch(() => null) : Promise.resolve(null)
  ]);
  if (account?.tenant) {
    const currencies = early && asked === account.tenant.id ? early : await api.get('/api/accounting/currencies').catch(() => null);
    if (currencies?.base) setBaseCurrency(currencies.base);
  }
  return account;
};

export const boot = async (asked: string): Promise<BootMe> => {
  // On a temporary access link: a short answer without the company's alerts and setup (migration 8810)
  if (await guestSession()) {
    const { data: g, error: e } = await getSupabase().schema('public').rpc('temp_access_boot');
    if (e) throw Object.assign(new Error(e.message), { status: e.code === 'PGRST301' ? 401 : 403 });
    if (g.base_currency) setBaseCurrency(g.base_currency);
    seedFieldRules(g.tenant.id, []);
    return { user: g.user, tenant: g.tenant, tenants: g.tenants };
  }
  const { data, error } = await getSupabase().schema('core').rpc('boot', { p_tenant: asked || null });
  if (error) {
    // Signed out on the database side: the same as the gateway's 401
    if (error.code === '42501' || error.code === 'PGRST301') {
      const err: any = new Error('Please sign in again');
      err.status = 401;
      throw err;
    }
    // Not deployed yet, or the database is briefly away: the old way still works
    return viaGateway(asked);
  }
  const tenantId = data?.tenant?.id || '';
  if (tenantId) {
    if (data.base_currency) setBaseCurrency(data.base_currency);
    seedFieldRules(tenantId, data.access?.fields);
    seedSetup(tenantId, data.setup);
    seedAlerts(data.notifications);
  }
  return { user: data.user, tenant: data.tenant || null, tenants: data.tenants || [] };
};
