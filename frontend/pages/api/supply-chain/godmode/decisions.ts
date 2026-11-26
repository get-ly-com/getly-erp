import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, signedIn } from '@/lib/serverDb';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET') return res.status(405).json({ error: 'Use GET' });

  try {
    const { token, tenant, db } = signedIn(req);
    const { requirement_id, decision_type } = req.query;

    // Call RPC function to get decisions
    const { data, error } = await db.rpc('godmode_get_decisions', {
      p_requirement_id: requirement_id || null,
      p_decision_type: decision_type || null
    });

    if (error) throw new RouteError(error.message);

    return res.status(200).json(data || []);
  } catch (err: any) {
    return res.status(err.status || 500).json({ error: err.message });
  }
}
