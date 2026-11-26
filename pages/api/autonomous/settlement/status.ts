import { NextApiRequest, NextApiResponse } from 'next';
import { getSettlementStatus, getSettlementMetrics } from '@/lib/orchestration/settlement-orchestrator';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  const { tenant_id } = req.query;

  if (!tenant_id) {
    return res.status(400).json({ error: 'Missing tenant_id' });
  }

  try {
    const status = await getSettlementStatus(tenant_id as string);
    const metrics = await getSettlementMetrics(tenant_id as string);

    res.status(200).json({ ...status, ...metrics });
  } catch (error) {
    console.error('Error fetching settlement status:', error);
    res.status(500).json({ error: 'Failed to fetch settlement status' });
  }
}
