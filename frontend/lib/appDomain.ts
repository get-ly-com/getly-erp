import { APP_HOSTS } from './appHosts';
import { currentTenantId, rpc } from './db';
import { getSupabase } from './supabase';

// A company's own web address for ErpJoy (migration 8960). Two records at the domain's DNS: one points the address here,
// one proves the company controls the domain. The server looks them up; the browser cannot say an address is proven.
export type AppDomain = {
  domain: string | null; status?: 'pending' | 'live' | 'problem'; detail?: string | null;
  checked_at?: string | null; live_at?: string | null; proof_name?: string; proof?: string;
};
export type DnsLine = { type: 'CNAME' | 'TXT'; name: string; value: string; why: string };
export const STATUS: Record<NonNullable<AppDomain['status']>, { label: string; pill: string }> = {
  pending: { label: 'Waiting for DNS', pill: 'pending' }, live: { label: 'Working', pill: 'active' }, problem: { label: 'Needs a fix', pill: 'rejected' }
};

export const domainProblem = (value: string): string | null => {
  const v = value.trim().toLowerCase().replace(/^https?:\/\//, '').replace(/[/:].*$/, '');
  if (!/^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.){2,}[a-z]{2,63}$/.test(v)) return 'Enter a full address like app.yourbrand.com.';
  return /(^|\.)(erpjoy\.com|get-ly\.com|vercel\.app)$/.test(v) ? 'Use a domain your business owns.' : null;
};

export const dnsLines = (d: AppDomain, target: string): DnsLine[] => d.domain ? [
  { type: 'CNAME', name: d.domain, value: target, why: 'Points the address to ErpJoy' },
  { type: 'TXT', name: d.proof_name || '', value: d.proof || '', why: 'Proves the domain is yours' }
] : [];

export const appDomainApi = {
  get: () => rpc<AppDomain>('core', 'app_domain'),
  save: (domain: string) => rpc<AppDomain>('core', 'app_domain_save', { p_domain: domain }),
  check: async (): Promise<AppDomain> => {
    const [tenant, { data }] = await Promise.all([currentTenantId(), getSupabase().auth.getSession()]);
    const r = await fetch('/api/setup/app-domain', {
      method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` }, body: JSON.stringify({ tenant })
    });
    const body = await r.json().catch(() => ({}));
    if (!r.ok) throw new Error(body.error || 'The check did not work. Try again in a few minutes.');
    return body;
  }
};

// A sign-in on a company's own address is kept by a domain that company controls. The database says who may stay signed in
// there: only people whose companies all belong to that customer, and never an ErpJoy admin. Everyone else is sent to our address.
export const SIGN_IN_AT_ERPJOY = 'https://app.erpjoy.com/login?here=1';
export async function leaveOwnAddress(host: string): Promise<boolean> {
  const auth = getSupabase().auth;
  const { data: ok, error } = await getSupabase().rpc('own_address_ok', { p_host: host.replace(/:\d+$/, '') });
  if (error || ok !== false) return false;   // cannot tell just now: asked again on the next page load
  await auth.signOut({ scope: 'local' });
  return true;
}

// The company whose address this is, or '' on ErpJoy's own addresses. Never stops the sign-in page from working.
export async function companyHere(host: string): Promise<string> {
  if (APP_HOSTS.test(host)) return '';
  try {
    const { data } = await getSupabase().rpc('app_by_domain', { p_host: host.replace(/:\d+$/, '') });
    return typeof (data as any)?.company === 'string' ? (data as any).company : '';
  } catch { return ''; }
}
