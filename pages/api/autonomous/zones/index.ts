import { NextApiRequest, NextApiResponse } from 'next';
import { getAllZones, getZonesByIndustry } from '@/lib/orchestration/zones-orchestrator';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  const { tenant_id, industry_id } = req.query;

  if (!tenant_id) {
    return res.status(400).json({ error: 'Missing tenant_id' });
  }

  try {
    if (industry_id) {
      const zones = await getZonesByIndustry(tenant_id as string, industry_id as string);
      res.status(200).json(zones);
    } else {
      const zones = await getAllZones(tenant_id as string);
      res.status(200).json(zones);
    }
  } catch (error) {
    console.error('Error fetching zones:', error);
    res.status(500).json({ error: 'Failed to fetch zones' });
  }
}
