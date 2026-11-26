import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, signedIn } from '@/lib/serverDb';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });

  try {
    const { token, tenant, db } = signedIn(req);
    const { network_id, requirement_json, optimization_strategy = 'balanced' } = req.body;

    if (!network_id) throw new RouteError('network_id is required');
    if (!requirement_json) throw new RouteError('requirement_json is required');

    // Call RPC to orchestrate supply chain
    const { data, error } = await db.schema('supply_chain').rpc('orchestrate_supply_chain', {
      p_network_id: network_id,
      p_requirement_json: requirement_json,
      p_optimization_strategy: optimization_strategy
    });

    if (error) throw new RouteError(error.message);

    return res.status(200).json(data);
  } catch (err: any) {
    return res.status(err.status || 500).json({ error: err.message });
  }
}
