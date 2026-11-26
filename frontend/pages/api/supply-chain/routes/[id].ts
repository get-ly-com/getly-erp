import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, signedIn } from '@/lib/serverDb';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET') return res.status(405).json({ error: 'Use GET' });

  try {
    const { token, tenant, db } = signedIn(req);
    const { id } = req.query;

    if (!id) throw new RouteError('Route ID is required');

    // Get route details
    const { data: route, error } = await db
      .schema('supply_chain')
      .from('routes')
      .select('*')
      .eq('id', id)
      .single();

    if (error) throw new RouteError('Route not found');

    return res.status(200).json(route);
  } catch (err: any) {
    return res.status(err.status || 500).json({ error: err.message });
  }
}
