import type { NextApiRequest, NextApiResponse } from 'next';
import { overLimit } from '@/lib/serverDb';
import { noStore, serverRpc } from '@/lib/serverRpc';

// Network systems (RADIUS or router script, usage collector, phone switch, monitoring tool) post here:
//   POST /api/isp/network   header X-Getly-Token: <key>   (or ?token=<key>)
// Body: {"action":"commands"} | {"action":"ack","results":[...]} | {"action":"usage","rows":[...]}
//       | {"action":"cdr","rows":[...]} | {"action":"alert","asset":"...","state":"down"}
// The key is the only credential; the database function checks it and does the work.
export const config = { api: { bodyParser: { sizeLimit: '4mb' } } };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return res.status(405).json({ error: 'Send data with POST' });
  }
  if (await overLimit(req, res, 'isp-network', 600)) return;
  const header = req.headers['x-getly-token'];
  const token = String((Array.isArray(header) ? header[0] : header) || req.query.token || '').trim().toLowerCase();
  if (!/^[0-9a-f]{48}$/.test(token)) return res.status(401).json({ error: 'Unknown connection' });
  const body = typeof req.body === 'string' ? safeJson(req.body) : req.body;
  if (!body || typeof body !== 'object') return res.status(400).json({ error: 'Send JSON' });
  const result = await serverRpc('isp_network_inbound', { p_token: token, p_payload: body });
  if (!result.ok) return res.status(result.status).json({ error: result.error });
  return res.status(200).json(result.data);
}

const safeJson = (text: string) => {
  try { return JSON.parse(text); } catch { return null; }
};
