import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, signedIn } from '@/lib/serverDb';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });

  try {
    const { token, tenant, db } = signedIn(req);
    const { network_id, requirement_text, optimization_type = 'balanced' } = req.body;

    if (!network_id || !requirement_text) throw new RouteError('network_id and requirement_text required');

    // Call RPC function to orchestrate
    const { data, error } = await db.rpc('godmode_orchestrate_by_requirement', {
      p_network_id: network_id,
      p_requirement_text: requirement_text,
      p_optimization_type: optimization_type
    });

    if (error) throw new RouteError(error.message);
    if (!data?.success) throw new RouteError(data?.error || 'Orchestration failed');

    return res.status(200).json(data);
  } catch (err: any) {
    return res.status(err.status || 500).json({ error: err.message });
  }
}
