import type { NextApiRequest, NextApiResponse } from 'next';
import { createClient, SupabaseClient } from '@supabase/supabase-js';
import { researchAiConnected as aiConnected } from '@/lib/claude';
import { type Ctx, finishArgs, research } from '@/lib/discoveryResearch';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';
import { dcall } from '@/lib/discoveryServer';
import { sameSecret } from '@/lib/waServer';
import { serviceKey, wakeKey } from '@/lib/serverKeys';

// POST /api/discovery/research
//   signed in:  { tenant, mode?: 'research' | 'watch' | 'new' }  -> { found, added, merged, in_crm, dropped, searches, cost }
//   nightly:    X-Einvoice-Key header, { nightly: true } -> one due run (pg_cron -> discovery.research_kick -> pg_net)
//
// Prospect research. Claude, with Anthropic's server-side web search and web fetch tools, turns the
// ideal customer (plus countries and languages) into search queries, finds matching companies,
// reads their public sites and returns structured prospects. The database (discovery.research_end)
// dedupes them by domain against Discovery and CRM and stores every claim with its source.
//
// Rules (also shown on the page):
//   * Public pages only. Anthropic's web tools do all fetching and respect robots.txt; this route
//     never fetches or scrapes anything itself.
//   * Never LinkedIn or Facebook (blocked in the tool settings; evidence from them is dropped here
//     and refused by the database).
//   * B2B company information only. No personal emails or private details: emails are stripped
//     from every text field. The one exception is the company's own general contact (email on
//     its own domain, main phone) read on its own website; the database re-checks that.
//   * Every claim must come from a page or site the web tools actually returned in this run;
//     claims without one are dropped, and a company with no sourced claim is dropped.
//   * Budget caps (searches a day, spend a month) are enforced in the database when the run starts
//     (discovery.research_begin sets max_searches); max_uses here never exceeds that.
//   * The demo company never calls the model.

export const config = { maxDuration: 300 };

async function nightly(req: NextApiRequest, res: NextApiResponse) {
  const key = wakeKey();
  if (!key) return res.status(503).json({ error: 'Nightly research isn’t switched on for this server yet' });
  const given = String(req.headers['x-einvoice-key'] || '');
  if (!(given && sameSecret(given, key))) return res.status(403).json({ error: 'Not allowed' });
  if (!aiConnected()) return res.status(503).json({ error: 'AI research is switched off in ErpJoy for now.' });
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL, anon = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !anon) return res.status(503).json({ error: 'The database connection isn’t configured on this server' });
  // The shared key only wakes this route; the database accepts the discovery service's own key (3212/3213)
  const dbKey = serviceKey('discovery');
  if (!dbKey) return res.status(503).json({ error: 'SERVER_KEY_DISCOVERY isn’t set on this server' });
  const db: SupabaseClient = createClient(url, anon, { auth: { persistSession: false, autoRefreshToken: false } });
  const ctx = await dcall<Ctx | null>(db, 'research_srv_next', { p_key: dbKey });
  if (!ctx) return res.status(200).json({ due: 0 });
  const outcome = await research(ctx);
  const saved = await dcall(db, 'research_srv_finish', { p_key: dbKey, p_tenant: ctx.tenant, p_run: ctx.run, ...finishArgs(outcome) });
  return res.status(200).json({ due: 1, mode: ctx.mode, ...(saved as object) });
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    if (req.headers['x-einvoice-key'] || req.body?.nightly) return await nightly(req, res);

    const { token, tenant, db } = signedIn(req);
    limit(`research:${subOf(token) || token.slice(-16)}`, 3);
    const mode = req.body?.mode === 'watch' ? 'watch' : req.body?.mode === 'new' ? 'new' : 'research';
    // Budget is checked and the run is logged before any model call
    const ctx = await dcall<Ctx>(db, 'research_start', { p_tenant: tenant, p_mode: mode });
    if (ctx.skipped) return res.status(200).json({ skipped: true, message: ctx.message });
    if (!aiConnected()) {
      await dcall(db, 'research_finish', { p_tenant: tenant, p_run: ctx.run, ...finishArgs({ items: [], queries: [], searches: 0, fetches: 0, cost: 0, error: 'AI research isn’t switched on for this server' }) });
      throw new RouteError('AI research isn’t switched on for this server', 503);
    }
    const outcome = await research(ctx);
    const saved = await dcall<any>(db, 'research_finish', { p_tenant: tenant, p_run: ctx.run, ...finishArgs(outcome) });
    await dcall(db, 'tag_trades', { p_tenant: tenant, p_items: outcome.items.map((i: any) => ({ domain: i.domain, trade: `${i.trade} ${i.industry}` })) }).catch(() => null);
    if (outcome.error) throw new RouteError(outcome.error, 502);
    res.status(200).json({ ...saved, searches: outcome.searches, cost: Math.round(outcome.cost * 100) / 100 });
  } catch (err) {
    sendError(res, err);
  }
}
