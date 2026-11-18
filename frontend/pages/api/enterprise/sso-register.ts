import type { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';
import { RouteError, sendError, signedIn } from '@/lib/serverDb';

// Registers (or updates) a company's SAML identity provider with Supabase Auth SSO.
// Off unless ENABLE_SSO=true. Needs SUPABASE_ACCESS_TOKEN (Management API, a token with access to
// the project), SUPABASE_PROJECT_REF and SUPABASE_SERVICE_ROLE_KEY. Supabase Auth SSO is SAML 2.0;
// OIDC settings are saved but not registered.
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    if (req.method !== 'POST') throw new RouteError('Use POST', 405);
    if (process.env.ENABLE_SSO !== 'true') throw new RouteError('Single sign-on isn’t switched on for this server yet', 503);
    const { tenant, db } = signedIn(req);

    // Checks the caller is an owner or admin of this company
    const { data: mine, error: mineError } = await db.schema('integrations').rpc('sso_get', { p_tenant: tenant });
    if (mineError) throw new RouteError(mineError.message, 403);
    if (!mine) throw new RouteError('Save your SSO settings first');

    const token = process.env.SUPABASE_ACCESS_TOKEN;
    const ref = process.env.SUPABASE_PROJECT_REF;
    const serviceKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
    if (!token || !ref || !serviceKey) throw new RouteError('SSO keys aren’t set on this server yet', 503);
    const admin = createClient(process.env.NEXT_PUBLIC_SUPABASE_URL as string, serviceKey, { auth: { persistSession: false } });

    const { data: row, error } = await admin.schema('integrations').from('sso_configs').select('*').eq('tenant_id', tenant).single();
    if (error || !row) throw new RouteError('Save your SSO settings first');
    if (row.protocol !== 'saml') throw new RouteError('Supabase single sign-on works with SAML 2.0. Choose SAML and add your identity provider’s metadata.');
    if (!row.domains?.length) throw new RouteError('Add at least one email domain');

    const body: Record<string, unknown> = {
      type: 'saml',
      domains: row.domains,
      attribute_mapping: { keys: { email: { name: 'email' }, name: { name: 'name', default: '' } } }
    };
    if (row.metadata_url) body.metadata_url = row.metadata_url; else body.metadata_xml = row.metadata_xml;

    const url = row.provider_id
      ? `https://api.supabase.com/v1/projects/${ref}/config/auth/sso/providers/${row.provider_id}`
      : `https://api.supabase.com/v1/projects/${ref}/config/auth/sso/providers`;
    const response = await fetch(url, {
      method: row.provider_id ? 'PUT' : 'POST',
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify(body)
    });
    const answer: any = await response.json().catch(() => ({}));
    if (!response.ok) {
      const problem = String(answer?.message || answer?.msg || `Supabase answered ${response.status}`).slice(0, 300);
      await admin.schema('integrations').rpc('sso_mark', { p_tenant: tenant, p_provider: null, p_error: problem });
      throw new RouteError(problem, 400);
    }
    await admin.schema('integrations').rpc('sso_mark', { p_tenant: tenant, p_provider: answer.id || row.provider_id, p_error: null });
    res.status(200).json({ registered: true, provider_id: answer.id || row.provider_id });
  } catch (err) {
    sendError(res, err);
  }
}
