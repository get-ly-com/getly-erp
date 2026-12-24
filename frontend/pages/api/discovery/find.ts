import type { NextApiRequest, NextApiResponse } from 'next';
import { researchAiConnected as aiConnected } from '@/lib/claude';
import { wanted } from '@/lib/discoveryFinder';
import { type Ctx, type Outcome, finishArgs, research } from '@/lib/discoveryResearch';
import { dcall } from '@/lib/discoveryServer';
import { RouteError, limit, noGuests, sendError, signedIn, subOf } from '@/lib/serverDb';

// POST /api/discovery/find  { tenant, ask?, segment? } -> { kind, found, added, merged, in_crm, hits, searches, cost }
// Finds companies from a request in plain words, from one to three customer websites (lookalikes), or for a saved
// segment. Same rules, sources and spend caps as /api/discovery/research (migration 9480).

export const config = { maxDuration: 300 };

const OFF = 'AI research isn’t switched on for this server';
const nothing = (error: string): Outcome => ({ items: [], queries: [], searches: 0, fetches: 0, cost: 0, error });

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    noGuests(token);
    limit(`find:${subOf(token) || token.slice(-16)}`, 4);
    const { kind, ask } = wanted(String(req.body?.ask || ''));
    const segment = req.body?.segment ? String(req.body.segment) : null;
    const ctx = await dcall<Ctx>(db, 'find_start', { p_tenant: tenant, p_kind: kind, p_ask: ask, p_segment: segment });
    if (ctx.skipped) return res.status(200).json({ skipped: true, message: ctx.message });
    const outcome = aiConnected() ? await research(ctx) : nothing(OFF);
    const saved = await dcall<Record<string, number>>(db, 'find_finish', { p_tenant: tenant, p_run: ctx.run, ...finishArgs(outcome) });
    if (outcome.error) throw new RouteError(outcome.error, outcome.error === OFF ? 503 : 502);
    await dcall(db, 'tag_trades', { p_tenant: tenant, p_items: outcome.items.map((i) => ({ domain: i.domain, trade: `${i.trade} ${i.industry}` })) })
      .catch((err: Error) => console.error('Discovery find: trades not tagged:', err.message));
    res.status(200).json({ kind, ...saved, searches: outcome.searches, cost: Math.round(outcome.cost * 100) / 100 });
  } catch (err) {
    sendError(res, err);
  }
}
