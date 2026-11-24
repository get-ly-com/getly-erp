import type { NextApiRequest, NextApiResponse } from 'next';
import { overLimit } from '@/lib/serverDb';
import { noStore, serverRpc } from '@/lib/serverRpc';

// Ad servers and playout systems post proof of play here:
//   POST /api/media/traffic   header X-Getly-Token: <key>   (or ?token=<key>)
// Body: one airing, {"airings":[...]}, or a list. Each airing:
//   {io_number, slot, run_date, status: aired|missed, aired_at, spots, impressions, proof, external_ref}
// Airings with an external_ref are added once, so retries are safe.
export const config = { api: { bodyParser: { sizeLimit: '2mb' } } };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return res.status(405).json({ error: 'Send airings with POST' });
  }
  if (await overLimit(req, res, 'media-traffic', 600)) return;
  const header = req.headers['x-getly-token'];
  const token = String((Array.isArray(header) ? header[0] : header) || req.query.token || '').trim().toLowerCase();
  if (!/^[0-9a-f]{48}$/.test(token)) return res.status(401).json({ error: 'Unknown connection' });
  const body = typeof req.body === 'string' ? safeJson(req.body) : req.body;
  if (!body || typeof body !== 'object') return res.status(400).json({ error: 'Send airings as JSON' });
  const result = await serverRpc('media_traffic_inbound', { p_token: token, p_payload: body });
  if (!result.ok) return res.status(result.status).json({ error: result.error });
  return res.status(200).json(result.data);
}

const safeJson = (text: string) => {
  try { return JSON.parse(text); } catch { return null; }
};
