import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, overLimit } from '@/lib/serverDb';
import { event } from '@/lib/guard';

// A customer's on-premises box reports a tamper or health event here, signed with its install key.
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  try {
    if (req.method !== 'POST') throw new RouteError('Use POST', 405);
    if (await overLimit(req, res, 'guard-event', 60)) return;
    res.status(200).json(await event(req));
  } catch (err: any) {
    res.status(err instanceof RouteError ? err.status : 500).json({ error: err instanceof RouteError ? err.message : 'Event failed' });
  }
}
