import { NextApiRequest, NextApiResponse } from 'next';
import { getOwnershipTree } from '@/lib/orchestration/equity-orchestrator';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  const { company_id } = req.query;

  if (!company_id) {
    return res.status(400).json({ error: 'Missing company_id' });
  }

  try {
    const tree = await getOwnershipTree(company_id as string);
    res.status(200).json(tree);
  } catch (error) {
    console.error('Error fetching ownership tree:', error);
    res.status(500).json({ error: 'Failed to fetch ownership tree' });
  }
}
