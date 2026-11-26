import { NextApiRequest, NextApiResponse } from 'next';
import { getPatentMetrics } from '@/lib/orchestration/ip-orchestrator';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  const { company_id } = req.query;

  if (!company_id) {
    return res.status(400).json({ error: 'Missing company_id' });
  }

  try {
    const metrics = await getPatentMetrics(company_id as string);
    res.status(200).json(metrics);
  } catch (error) {
    console.error('Error fetching patent metrics:', error);
    res.status(500).json({ error: 'Failed to fetch patent metrics' });
  }
}
