import type { NextApiRequest, NextApiResponse } from 'next';
import { noStore, serverRpc } from '@/lib/serverRpc';

// Booking channels (or any middleware) post reservations here:
//   POST /api/hotel/inbound?token=<channel token>   or header  X-Getly-Token: <channel token>
// Body: one booking, { reservation: {...} }, or a list. Each is created, updated or cancelled once,
// keyed on the channel's reservation number, so retries are safe. The token is the only key.
export const config = { api: { bodyParser: { sizeLimit: '256kb' } } };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return res.status(405).json({ error: 'Send bookings with POST' });
  }
  const header = req.headers['x-getly-token'];
  const token = String((Array.isArray(header) ? header[0] : header) || req.query.token || '').trim().toLowerCase();
  if (!/^[0-9a-f]{48}$/.test(token)) return res.status(401).json({ error: 'Unknown channel' });
  const body = typeof req.body === 'string' ? safeJson(req.body) : req.body;
  if (!body || typeof body !== 'object') return res.status(400).json({ error: 'Send a booking as JSON' });

  const result = await serverRpc('hotel_channel_inbound', { p_token: token, p_payload: body });
  if (!result.ok) return res.status(result.status).json({ error: result.error });
  return res.status(200).json(result.data);
}

const safeJson = (text: string) => {
  try { return JSON.parse(text); } catch { return null; }
};
