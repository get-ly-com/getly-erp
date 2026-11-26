import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, signedIn } from '@/lib/serverDb';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });

  try {
    const { token, tenant, db } = signedIn(req);
    const { route_id } = req.body;

    if (!route_id) throw new RouteError('route_id is required');

    // Finalize orchestration and create order assignments
    const { data, error } = await db.schema('supply_chain').rpc('finalize_orchestration', {
      p_route_id: route_id
    });

    if (error) throw new RouteError(error.message);

    return res.status(200).json(data);
  } catch (err: any) {
    return res.status(err.status || 500).json({ error: err.message });
  }
}
