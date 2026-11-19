import type { NextApiRequest, NextApiResponse } from 'next';
import { openApi } from '@/lib/apiSpec';

// The public API as an OpenAPI 3.1 document, for Postman, code generators and the docs page
export default function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'public, max-age=300');
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.status(200).json(openApi());
}
