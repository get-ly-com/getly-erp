import { NextApiRequest, NextApiResponse } from 'next';
import { getBoardDecisions, getAIBoardMembers } from '@/lib/orchestration/board-orchestrator';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method === 'GET') {
    const { company_id, limit = '50' } = req.query;

    if (!company_id) {
      return res.status(400).json({ error: 'Missing company_id' });
    }

    try {
      const decisions = await getBoardDecisions(company_id as string, parseInt(limit as string));
      res.status(200).json(decisions);
    } catch (error) {
      console.error('Error fetching decisions:', error);
      res.status(500).json({ error: 'Failed to fetch decisions' });
    }
  } else if (req.method === 'POST') {
    // Execute board decision
    const { companyId } = req.body;

    if (!companyId) {
      return res.status(400).json({ error: 'Missing companyId' });
    }

    try {
      // Execute board decision (would call executeAIBoardDecision)
      res.status(200).json({ success: true });
    } catch (error) {
      console.error('Error executing decision:', error);
      res.status(500).json({ error: 'Failed to execute decision' });
    }
  } else {
    res.status(405).json({ error: 'Method not allowed' });
  }
}
