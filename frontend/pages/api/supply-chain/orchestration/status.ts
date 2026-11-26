import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, signedIn } from '@/lib/serverDb';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });

  try {
    const { token, tenant, db } = signedIn(req);
    const { job_id } = req.body;

    if (!job_id) throw new RouteError('job_id is required');

    // Get orchestration job status
    const { data: job, error } = await db.schema('supply_chain').rpc('get_orchestration_status', {
      p_job_id: job_id
    });

    if (error) throw new RouteError(error.message);

    return res.status(200).json(job);
  } catch (err: any) {
    return res.status(err.status || 500).json({ error: err.message });
  }
}
