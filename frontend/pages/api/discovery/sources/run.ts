import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';
import { dcall } from '@/lib/discoveryServer';
import { sourceByCode, type SourceCode } from '@/lib/discoverySources/catalogue';
import { runAdapter, type Ctx } from '@/lib/discoverySources/adapters';

// POST /api/discovery/sources/run  { tenant, code, action: 'test' | 'run', input?, prospect? }
// test: one tiny query (two results at most), nothing saved. run: up to 20 results saved as
// prospects with evidence (or contacts, for enrichment sources).
// discovery.source_server_begin checks the server key (EINVOICE_SERVER_KEY), the person's role and
// the company's daily cap in SQL, then hands over that source's key from Vault for this run only.
// Every outbound call is logged with discovery.source_server_log. The browser never sees a key.

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const serverKey = () => {
  const key = process.env.EINVOICE_SERVER_KEY || '';
  if (key.length < 32) throw new RouteError('Data sources aren’t switched on for this server yet', 503);
  return key;
};

export const config = { api: { bodyParser: { sizeLimit: '32kb' } } };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    limit(`sources:${subOf(token) || token.slice(-16)}`, 15);
    const def = sourceByCode(String(req.body?.code || ''));
    if (!def) throw new RouteError('Unknown source');
    const code = def.code as SourceCode;
    const test = req.body?.action === 'test';
    const prospect = req.body?.prospect && UUID.test(String(req.body.prospect)) ? String(req.body.prospect) : null;
    const key = serverKey();

    const begin = await dcall<any>(db, 'source_server_begin', { p_key: key, p_tenant: tenant, p_code: code, p_test: test });
    const input: Record<string, string> = {};
    for (const f of def.fields) {
      const given = req.body?.input?.[f.name];
      const saved = begin.config?.[f.name];
      const v = given != null && String(given).trim() !== '' ? given : saved;
      if (v != null) input[f.name] = String(v).slice(0, 4000);
    }

    const ctx: Ctx = {
      secret: begin.secret || null, contactEmail: begin.contact_email || null, companyName: begin.company_name || null,
      limit: test ? 2 : 20,
      log: async (host, ok, status, ms, error) => {
        await dcall(db, 'source_server_log', { p_key: key, p_tenant: tenant, p_code: code, p_host: host, p_ok: ok, p_status: status,
          p_ms: ms, p_found: null, p_error: error || null, p_test: test }).catch(() => null);
      }
    };

    let result;
    try {
      result = await runAdapter(code, ctx, input, test);
    } catch (err: any) {
      const message = err?.message || 'That source couldn’t be read';
      if (!test) await dcall(db, 'source_server_finish', { p_key: key, p_tenant: tenant, p_code: code, p_found: null, p_error: message }).catch(() => null);
      throw err instanceof RouteError ? err : new RouteError(message, 502);
    }

    const found = result.contacts ? result.contacts.rows.length : result.prospects.length;
    let saved: { added: number; evidence: number } | null = null;
    let contactsSaved: number | null = null;
    if (!test) {
      if (result.contacts) {
        contactsSaved = await dcall<number>(db, 'save_source_contacts', {
          p_tenant: tenant, p_code: code, p_domain: result.contacts.domain, p_company: result.contacts.company || null, p_prospect: prospect, p_rows: result.contacts.rows
        });
      }
      if (result.prospects.length) {
        const items = prospect && result.prospects.length === 1 ? [{ ...result.prospects[0], prospect_id: prospect }] : result.prospects;
        saved = await dcall(db, 'save_source_results', { p_tenant: tenant, p_code: code, p_items: items });
      }
    }
    if (!test) await dcall(db, 'source_server_finish', { p_key: key, p_tenant: tenant, p_code: code, p_found: found, p_error: null }).catch(() => null);

    res.status(200).json({
      test, found,
      added: saved?.added ?? 0, evidence: saved?.evidence ?? 0, contacts_saved: contactsSaved,
      check: (result as any).check || null,
      preview: result.contacts
        ? result.contacts.rows.slice(0, 5).map((r) => ({ title: r.name || r.email, line: [r.title, r.email].filter(Boolean).join(' · ') }))
        : result.prospects.slice(0, 5).map((p) => ({ title: p.company, line: p.evidence[0]?.summary || p.signal || '', url: p.evidence[0]?.url || p.link || null }))
    });
  } catch (err) {
    sendError(res, err);
  }
}
