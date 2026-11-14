import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';
import { dcall, fetchPublic, parseJson, parseRss } from '@/lib/discoveryServer';

// POST /api/discovery/pull  { tenant, source }
// Reads one public feed and hands its items to discovery.add_prospects as the signed-in person.
// A failure is saved on the source so the page can say what went wrong.
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    const sourceId = String(req.body?.source || '');
    limit(`pull:${subOf(token) || token.slice(-16)}`, 30);
    const source = await dcall<any>(db, 'get_source', { p_tenant: tenant, p_source: sourceId });
    if (!source.active) throw new RouteError('This source is paused');
    if (source.kind === 'agent') throw new RouteError('This is a discovery agent. It runs by itself once a day.');
    try {
      const { text } = await fetchPublic(source.url);
      const items = source.kind === 'json' ? parseJson(text, source.items_path, source.fields || {}, source.name) : parseRss(text, source.name);
      const added = await dcall<number>(db, 'add_prospects', { p_tenant: tenant, p_source: sourceId, p_items: items, p_error: null });
      res.status(200).json({ found: items.length, added });
    } catch (err: any) {
      if (err instanceof RouteError && err.status !== 400) throw err;
      const message = err?.name === 'TimeoutError' ? 'The feed took too long to answer' : err?.message || 'The feed couldn’t be read';
      await dcall(db, 'add_prospects', { p_tenant: tenant, p_source: sourceId, p_items: [], p_error: message }).catch(() => null);
      throw new RouteError(message);
    }
  } catch (err) {
    sendError(res, err);
  }
}
