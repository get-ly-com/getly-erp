import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, signedIn } from '@/lib/serverDb';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });

  try {
    const { token, tenant, db } = signedIn(req);
    const { network_id, requirement_id, goal = 'balanced' } = req.body;

    if (!network_id || !requirement_id) throw new RouteError('network_id and requirement_id required');

    // Call RPC function to optimize
    const { data, error } = await db.rpc('godmode_optimize_for_target', {
      p_network_id: network_id,
      p_requirement_id: requirement_id,
      p_goal: goal
    });

    if (error) throw new RouteError(error.message);
    if (!data?.success) throw new RouteError(data?.error || 'Optimization failed');

    return res.status(200).json(data);
  } catch (err: any) {
    return res.status(err.status || 500).json({ error: err.message });
  }
}
