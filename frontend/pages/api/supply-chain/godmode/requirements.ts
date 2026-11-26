import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, signedIn } from '@/lib/serverDb';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET') return res.status(405).json({ error: 'Use GET' });

  try {
    const { token, tenant, db } = signedIn(req);
    const { network_id, status } = req.query;

    // Call RPC function to get requirements
    const { data, error } = await db.rpc('godmode_get_requirements', {
      p_network_id: network_id || null,
      p_status: status || null
    });

    if (error) throw new RouteError(error.message);

    return res.status(200).json(data || []);
  } catch (err: any) {
    return res.status(err.status || 500).json({ error: err.message });
  }
}
