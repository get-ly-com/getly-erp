import { NextApiRequest, NextApiResponse } from 'next';
import { getAIBoardMembers } from '@/lib/orchestration/board-orchestrator';

export default function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  try {
    const members = getAIBoardMembers();
    res.status(200).json(members);
  } catch (error) {
    console.error('Error fetching board members:', error);
    res.status(500).json({ error: 'Failed to fetch board members' });
  }
}
