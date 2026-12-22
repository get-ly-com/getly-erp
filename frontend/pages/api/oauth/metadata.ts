import type { NextApiRequest, NextApiResponse } from 'next';
import { openToTools, resourceMetadata, serverMetadata, siteOrigin } from '@/lib/mcp/site';

// Where AI tools find out how to sign in. next.config.js sends the two /.well-known/ addresses here.
export default function handler(req: NextApiRequest, res: NextApiResponse) {
  const origin = siteOrigin(req);
  if (!origin) return res.status(404).json({ error: 'Not found' });
  if (openToTools(req, res, 'GET')) return;
  return res.status(200).json(req.query.about === 'server' ? serverMetadata(origin) : resourceMetadata(origin));
}
