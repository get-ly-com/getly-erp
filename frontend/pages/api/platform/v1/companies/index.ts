import type { NextApiRequest, NextApiResponse } from 'next';
import { companiesCall } from '@/lib/companyApiServer';

// GET  /api/platform/v1/companies?after=<company id>   up to 50, newest first
// POST /api/platform/v1/companies  { name, owner_email, external_id? }
export const config = { api: { bodyParser: { sizeLimit: '16kb' } } };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method === 'GET') return companiesCall(req, res, 'list', typeof req.query.after === 'string' ? req.query.after : null);
  if (req.method === 'POST') return companiesCall(req, res, 'create', null);
  res.setHeader('Allow', 'GET, POST');
  return res.status(405).json({ error: 'Use GET or POST' });
}
