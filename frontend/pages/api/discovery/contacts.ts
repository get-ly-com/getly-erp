import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';
import { dcall } from '@/lib/discoveryServer';

// POST /api/discovery/contacts
//   { tenant, action: 'search', domain, company?, prospect? } -> { saved, contacts }
//   { tenant, action: 'verify', contact }                     -> { contact }
// Looks up people at a company through the company's own Hunter.io account (pay per use, their key).
// Only Hunter's official API is called; nothing is scraped. The key is read from Vault by
// discovery.enrich_server_context, which only answers this server (EINVOICE_SERVER_KEY), and it is
// sent in the X-API-KEY header, never in a URL. The browser never sees it.

const HUNTER = 'https://api.hunter.io/v2';
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const serverKey = () => {
  const key = process.env.EINVOICE_SERVER_KEY || '';
  if (key.length < 32) throw new RouteError('Contact lookup isn’t switched on for this server yet', 503);
  return key;
};

const cleanDomain = (raw: string) => String(raw || '').trim().toLowerCase()
  .replace(/^[a-z]+:\/\//, '').replace(/[/?#:].*$/, '').replace(/^www\./, '');

async function hunter(path: string, params: Record<string, string>, apiKey: string) {
  const url = `${HUNTER}/${path}?${new URLSearchParams(params).toString()}`;
  let response: Response;
  try {
    response = await fetch(url, { headers: { 'X-API-KEY': apiKey, Accept: 'application/json' }, signal: AbortSignal.timeout(20000) });
  } catch (err: any) {
    throw new RouteError(err?.name === 'TimeoutError' ? 'Hunter took too long to answer. Try again.' : 'We couldn’t reach Hunter. Try again shortly.', 502);
  }
  const json: any = await response.json().catch(() => null);
  if (response.status === 202) throw new RouteError('Hunter is still checking this address. Try again in a minute.', 409);
  if (!response.ok) {
    const detail = json?.errors?.[0]?.details;
    const message = response.status === 401 ? 'Hunter didn’t accept the API key. An owner or admin can paste a new one.'
      : response.status === 429 ? 'Your Hunter plan has run out of lookups, or too many were sent at once. Check your Hunter account.'
        : response.status === 403 ? 'Your Hunter plan doesn’t allow this lookup.'
          : detail || `Hunter answered ${response.status}`;
    throw new RouteError(message, response.status === 401 || response.status === 403 ? 400 : 502);
  }
  return json?.data || {};
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    limit(`contacts:${subOf(token) || token.slice(-16)}`, 20);
    const action = String(req.body?.action || 'search');
    const key = serverKey();

    if (action === 'search') {
      const domain = cleanDomain(req.body?.domain);
      if (!/^[a-z0-9.-]+\.[a-z]{2,}$/.test(domain) || domain.length > 253) throw new RouteError('Enter a company website, like acme.com');
      const prospect = req.body?.prospect && UUID.test(String(req.body.prospect)) ? String(req.body.prospect) : null;
      const ctx = await dcall<any>(db, 'enrich_server_context', { p_key: key, p_tenant: tenant });
      let data: any;
      try {
        data = await hunter('domain-search', { domain, limit: '10' }, ctx.secret);
      } catch (err: any) {
        await dcall(db, 'note_enrich_error', { p_tenant: tenant, p_error: err.message }).catch(() => null);
        throw err;
      }
      const rows = (Array.isArray(data.emails) ? data.emails : []).map((e: any) => ({
        email: String(e?.value || ''),
        name: [e?.first_name, e?.last_name].filter(Boolean).join(' ') || null,
        title: e?.position || null,
        confidence: typeof e?.confidence === 'number' ? e.confidence : null,
        linkedin: typeof e?.linkedin === 'string' && e.linkedin ? (e.linkedin.startsWith('http') ? e.linkedin : `https://www.linkedin.com/in/${e.linkedin}`) : null,
        verify_status: e?.verification?.status === 'valid' ? 'valid' : e?.verification?.status === 'invalid' ? 'invalid' : null
      })).filter((r: any) => r.email);
      const company = String(req.body?.company || data.organization || '').slice(0, 200) || null;
      const saved = await dcall<any>(db, 'save_contacts', { p_tenant: tenant, p_domain: domain, p_company: company, p_prospect: prospect, p_rows: rows });
      return res.status(200).json({ ...saved, found: rows.length });
    }

    if (action === 'verify') {
      const id = String(req.body?.contact || '');
      if (!UUID.test(id)) throw new RouteError('Pick a person to check');
      const contact = await dcall<any>(db, 'contact_for_verify', { p_tenant: tenant, p_contact: id });
      const ctx = await dcall<any>(db, 'enrich_server_context', { p_key: key, p_tenant: tenant });
      const data = await hunter('email-verifier', { email: contact.email }, ctx.secret);
      const known = ['valid', 'invalid', 'accept_all', 'webmail', 'disposable', 'unknown'];
      const status = known.includes(data.status) ? data.status : 'unknown';
      const saved = await dcall<any>(db, 'save_verification', {
        p_tenant: tenant, p_contact: id, p_status: status, p_score: typeof data.score === 'number' ? Math.round(data.score) : null
      });
      return res.status(200).json({ contact: saved });
    }

    throw new RouteError('Unknown action');
  } catch (err) {
    sendError(res, err);
  }
}
