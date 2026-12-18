import type { NextApiRequest, NextApiResponse } from 'next';
import { promises as dns } from 'dns';
import { createClient } from '@supabase/supabase-js';
import { limitShared, RouteError, sendError, signedIn } from '@/lib/serverDb';

// Checks the DNS TXT record that proves a company owns an email domain, then marks it verified.
// The owner adds:  _erpjoy-verify.<domain>  TXT  "erpjoy-verify=<token>"
// Off unless ENABLE_SSO=true. Needs SUPABASE_SERVICE_ROLE_KEY to record the result.
const CHECKS_PER_TEN_MINUTES = 20;
const DNS_TIMEOUT_MS = 5000;

type DomainRow = { domain: string; record_name: string; record_value: string };

const withTimeout = <T,>(work: Promise<T>, ms: number) =>
  Promise.race([work, new Promise<never>((_, reject) => setTimeout(() => reject(new Error('timeout')), ms))]);

async function txtRecords(name: string): Promise<string[]> {
  try {
    const rows = await withTimeout(dns.resolveTxt(name), DNS_TIMEOUT_MS);
    return rows.map((chunks) => chunks.join('').trim());
  } catch (err: any) {
    if (err?.code === 'ENOTFOUND' || err?.code === 'ENODATA') return [];
    throw new RouteError('We couldn’t reach DNS just now. Try again in a minute.', 503);
  }
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    if (req.method !== 'POST') throw new RouteError('Use POST', 405);
    if (process.env.ENABLE_SSO !== 'true') throw new RouteError('Single sign-on isn’t switched on for this server yet', 503);
    const { tenant, db } = signedIn(req);
    const domain = String(req.body?.domain || '').trim().toLowerCase();
    if (!domain) throw new RouteError('Choose a domain to check');
    await limitShared(`sso-verify:${tenant}`, CHECKS_PER_TEN_MINUTES, 600);

    // As the signed-in person: only an owner or admin of this company gets the list
    const { data: list, error: listError } = await db.schema('integrations').rpc('sso_domains_list', { p_tenant: tenant });
    if (listError) throw new RouteError(listError.message, 403);
    const row = ((list as DomainRow[]) || []).find((d) => d.domain === domain);
    if (!row) throw new RouteError('That domain isn’t in your single sign-on settings');

    const serviceKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
    if (!serviceKey) throw new RouteError('SSO keys aren’t set on this server yet', 503);

    const found = await txtRecords(row.record_name);
    const ok = found.includes(row.record_value);
    const problem = ok ? null : found.length
      ? `Found a record at ${row.record_name}, but its value doesn’t match`
      : `No TXT record at ${row.record_name} yet (DNS changes can take up to an hour)`;

    const admin = createClient(process.env.NEXT_PUBLIC_SUPABASE_URL as string, serviceKey, { auth: { persistSession: false } });
    const { data: status, error } = await admin.schema('integrations').rpc('sso_domain_mark', {
      p_tenant: tenant, p_domain: domain, p_ok: ok, p_error: problem
    });
    if (error) throw new RouteError(error.message, 400);
    res.status(200).json({ domain, status, problem: status === 'verified' ? null : problem });
  } catch (err) {
    sendError(res, err);
  }
}
