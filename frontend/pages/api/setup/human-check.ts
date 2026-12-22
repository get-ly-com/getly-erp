import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, clientIp, noGuests, overLimit, sendError, tokenOf, userClient } from '@/lib/serverDb';
import { anyServiceKey } from '@/lib/serverKeys';
import { isHuman } from '@/lib/turnstile';

// GET  /api/setup/human-check             is the robot check set up on this server?
// POST /api/setup/human-check { answer }  asks Cloudflare about the answer, then notes that this signed-in person passed
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  const secret = process.env.TURNSTILE_SECRET_KEY || '';
  if (req.method === 'GET') return res.json({ ready: Boolean(secret && process.env.NEXT_PUBLIC_TURNSTILE_SITE_KEY && anyServiceKey()) });
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  if (await overLimit(req, res, 'human-check', 20, 600)) return;
  try {
    const token = tokenOf(req);
    if (!token) throw new RouteError('Sign in first', 401);
    noGuests(token);
    if (!secret) throw new RouteError('The robot check is not set up yet', 503);
    if (!(await isHuman(secret, req.body?.answer, clientIp(req)))) throw new RouteError('The robot check didn’t pass. Please try it again.', 400);
    const { error } = await userClient(token).rpc('srv_human_checked', { p_key: anyServiceKey() });
    if (error) throw new RouteError(error.message, 400);
    res.json({ ok: true });
  } catch (err) {
    sendError(res, err);
  }
}
