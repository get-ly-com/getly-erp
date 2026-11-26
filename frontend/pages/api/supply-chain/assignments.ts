import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, signedIn } from '@/lib/serverDb';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET') return res.status(405).json({ error: 'Use GET' });

  try {
    const { token, tenant, db } = signedIn(req);
    const { route_id } = req.query;

    if (!route_id) throw new RouteError('route_id is required');

    // Get order assignments for route
    const { data: assignments, error } = await db
      .schema('supply_chain')
      .from('order_assignments')
      .select('*')
      .eq('route_id', route_id)
      .order('tier_level', { ascending: true });

    if (error) throw new RouteError(error.message);

    return res.status(200).json(assignments || []);
  } catch (err: any) {
    return res.status(err.status || 500).json({ error: err.message });
  }
}
