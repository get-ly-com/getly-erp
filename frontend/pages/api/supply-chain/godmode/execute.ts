import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, signedIn } from '@/lib/serverDb';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });

  try {
    const { token, tenant, db } = signedIn(req);
    const { optimization_id, plan_steps } = req.body;

    if (!optimization_id) throw new RouteError('optimization_id required');

    // Call RPC function to execute plan
    const { data, error } = await db.rpc('godmode_execute_sourcing_plan', {
      p_optimization_id: optimization_id,
      p_plan_steps: plan_steps || null
    });

    if (error) throw new RouteError(error.message);
    if (!data?.success) throw new RouteError(data?.error || 'Execution failed');

    return res.status(200).json(data);
  } catch (err: any) {
    return res.status(err.status || 500).json({ error: err.message });
  }
}
