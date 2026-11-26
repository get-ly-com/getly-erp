import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, signedIn } from '@/lib/serverDb';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });

  try {
    const { token, tenant, db } = signedIn(req);
    const { requirement_text, network_id } = req.body;

    if (!requirement_text) throw new RouteError('requirement_text required');

    // Call RPC function to validate requirement
    const { data, error } = await db.rpc('godmode_validate_requirement', {
      p_requirement_text: requirement_text,
      p_network_id: network_id
    });

    if (error) throw new RouteError(error.message);

    return res.status(200).json(data);
  } catch (err: any) {
    return res.status(err.status || 500).json({ error: err.message });
  }
}
