import type { NextApiRequest, NextApiResponse } from 'next';
import { companiesCall } from '@/lib/companyApiServer';

// GET   /api/platform/v1/companies/<id>
// PATCH /api/platform/v1/companies/<id>  { plan?, status?, space_gb?, owner_email? }
export const config = { api: { bodyParser: { sizeLimit: '16kb' } } };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  const id = String(req.query.id || '');
  if (req.method === 'GET') return companiesCall(req, res, 'get', id);
  if (req.method === 'PATCH') return companiesCall(req, res, 'update', id);
  res.setHeader('Allow', 'GET, PATCH');
  return res.status(405).json({ error: 'Use GET or PATCH' });
}
