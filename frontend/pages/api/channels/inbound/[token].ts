import type { NextApiRequest, NextApiResponse } from 'next';
import { serverRpc } from '@/lib/serverRpc';

// Inbound orders for one sales channel (Amazon, Daraz, Noon, Foodpanda, Uber Eats, Talabat or other).
//   POST /api/channels/inbound/<channel token>
//   Body: one order, a list of orders, or { "orders": [...] }
//   Order: { external_ref, customer_name?, email?, phone?, address?, city?, country?, shipping?, commission?,
//            items: [{ sku?, name?, quantity, unit_price }] }
// The token is the secret. Each platform order number is only ever made into one order, so retries are safe.

export const config = { api: { bodyParser: { sizeLimit: '1mb' } } };

const TOKEN = /^[0-9a-f]{48}$/;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  const token = String(req.query.token || '');
  if (!TOKEN.test(token)) return res.status(404).json({ error: 'Not found' });
  const body = req.body;
  if (!body || typeof body !== 'object') return res.status(400).json({ error: 'Send the order as JSON' });

  const result = await serverRpc('channel_inbound', { p_token: token, p_payload: body });
  if (!result.ok) {
    const status = result.status === 401 ? 404 : result.status;
    return res.status(status).json({ error: result.status === 401 ? 'Not found' : result.error });
  }
  // 200 even when some orders failed: they are kept with the reason and can be retried in the app
  return res.status(200).json(result.data);
}
