import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, clientIp, limitShared, sendError, shortHash, userClient } from '@/lib/serverDb';

// Usage reported by the company's OWN app (migration 6973), priced on its subscriptions and charged through its own gateway:
//   POST /api/billing/usage
//   Authorization: Bearer <ErpJoy API key with write access>
//   { "subscription": "SUB-0012" | "<id>", "addon": "API calls" | "<add-on id>", "quantity": 25, "id": "your-request-id", "note": "optional" }
// Send the same "id" again (a retry) and it is counted once. Prepaid units are used first.

const MAX_BODY_KEYS = 8;

function apiKey(req: NextApiRequest) {
  const auth = String(req.headers.authorization || '');
  if (auth.toLowerCase().startsWith('bearer ')) return auth.slice(7).trim();
  return String(req.headers['x-api-key'] || '').trim();
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return res.status(405).json({ error: 'Use POST' });
  }
  try {
    const key = apiKey(req);
    if (!key || key.length > 200) throw new RouteError('Send your ErpJoy API key as "Authorization: Bearer <key>"', 401);
    await limitShared(`subusage:ip:${clientIp(req) || 'unknown'}`, 600, 60);
    await limitShared(`subusage:key:${shortHash(key)}`, 600, 60);
    const body = req.body && typeof req.body === 'object' ? req.body : {};
    if (Object.keys(body).length > MAX_BODY_KEYS) throw new RouteError('Too many fields', 400);
    const quantity = Number(body.quantity);
    if (!Number.isFinite(quantity) || quantity <= 0) throw new RouteError('quantity must be a number above zero', 400);
    const text = (v: unknown, max: number) => (v == null ? null : String(v).slice(0, max));

    const { data, error } = await userClient('').rpc('sub_api_usage', {
      p_api_key: key,
      p_subscription: text(body.subscription, 60) || '',
      p_addon: text(body.addon, 120) || '',
      p_quantity: quantity,
      p_request_id: text(body.id, 100),
      p_note: text(body.note, 500)
    });
    if (error) {
      const status = error.code === '28000' ? 401 : error.code === '42501' ? 403 : /not found|No usage add-on/.test(error.message) ? 404 : 400;
      throw new RouteError(error.message, status);
    }
    return res.status(data?.duplicate ? 200 : 201).json(data);
  } catch (err) {
    sendError(res, err);
  }
}
