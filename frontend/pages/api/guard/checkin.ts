import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, overLimit } from '@/lib/serverDb';
import { checkin } from '@/lib/guard';

// A customer's on-premises box checks in here. No customer business data is sent or accepted.
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  try {
    if (req.method !== 'POST') throw new RouteError('Use POST', 405);
    if (await overLimit(req, res, 'guard-checkin', 30)) return;
    res.status(200).json(await checkin(req));
  } catch (err: any) {
    res.status(err instanceof RouteError ? err.status : 500).json({ error: err instanceof RouteError ? err.message : 'Check-in failed' });
  }
}
