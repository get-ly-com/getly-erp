import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, clientIp, limitShared, sendError, shortHash, userClient } from '@/lib/serverDb';

// What a subscription includes right now (migration 6972), for the company's OWN app:
//   GET /api/billing/entitlements/:token   -> { subscription, status, active, features: [{ key, label, limit }] }
// :token is the subscription's private link token (the same one as /billing/:token). The company's app keeps it per
// customer and checks it to switch features on or off. A null limit means included with no limit.

const TOKEN = /^[0-9a-f]{64}$/;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  res.setHeader('Access-Control-Allow-Origin', '*');
  if (req.method === 'OPTIONS') return res.status(204).end();
  if (req.method !== 'GET') {
    res.setHeader('Allow', 'GET');
    return res.status(405).json({ error: 'Use GET' });
  }
  const token = String(req.query.token || '');
  try {
    if (!TOKEN.test(token)) throw new RouteError('Subscription not found', 404);
    await limitShared(`subent:ip:${clientIp(req) || 'unknown'}`, 120, 60);
    await limitShared(`subent:sub:${shortHash(token)}`, 120, 60);
    const { data, error } = await userClient('').rpc('sub_portal_features', { p_token: token });
    if (error) throw new RouteError('That didn’t work', 400);
    if (!data) throw new RouteError('Subscription not found', 404);
    return res.status(200).json(data);
  } catch (err) {
    sendError(res, err);
  }
}
