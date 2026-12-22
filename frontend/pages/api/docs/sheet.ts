import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, clientIp, limit, sendError, shortHash } from '@/lib/serverDb';
import { noStore, serverRpc } from '@/lib/serverRpc';

// POST /api/docs/sheet { token, seen? }: the spreadsheet behind an embed code (migration 8980). No login: the token
// is the key. The database checks it and gives back values only: no formulas, notes or hidden parts.
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  res.setHeader('X-Robots-Tag', 'noindex');
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  try {
    const token = String(req.body?.token || '');
    if (!/^[0-9a-f]{64}$/.test(token)) throw new RouteError('This spreadsheet is no longer shown here', 404);
    limit(`sheet:${shortHash(clientIp(req) || 'none')}`, 60);
    const out = await serverRpc('sheet_embed_open', { p_token: token, p_seen: Number.isInteger(req.body?.seen) ? req.body.seen : null });
    // 404 only when the link is dead, so a page already showing it can tell that from a passing fault
    if (!out.ok) throw new RouteError(out.error, out.code === 'P0001' ? 404 : 502);
    return res.status(200).json(out.data);
  } catch (err) { sendError(res, err); }
}
