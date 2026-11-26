import { NextApiRequest, NextApiResponse } from 'next';
import { getAnomalies } from '@/lib/orchestration/governance-orchestrator';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  const { tenant_id, severity = 'high' } = req.query;

  if (!tenant_id) {
    return res.status(400).json({ error: 'Missing tenant_id' });
  }

  try {
    const anomalies = await getAnomalies(
      tenant_id as string,
      (severity as 'high' | 'critical') || 'high'
    );
    res.status(200).json(anomalies);
  } catch (error) {
    console.error('Error fetching anomalies:', error);
    res.status(500).json({ error: 'Failed to fetch anomalies' });
  }
}
