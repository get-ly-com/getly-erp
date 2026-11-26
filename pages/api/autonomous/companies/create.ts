import { NextApiRequest, NextApiResponse } from 'next';
import { createCompanyGenesis } from '@/lib/orchestration/genesis-orchestrator';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  const { name, country, industry, tenantId } = req.body;

  if (!name || !country || !industry || !tenantId) {
    return res.status(400).json({ error: 'Missing required fields' });
  }

  try {
    const result = await createCompanyGenesis({
      name,
      country,
      industry,
      tenantId,
    });

    res.status(200).json(result);
  } catch (error) {
    console.error('Error creating company:', error);
    res.status(500).json({ error: 'Failed to create company' });
  }
}
