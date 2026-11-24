import type { NextApiRequest, NextApiResponse } from 'next';

// MoMo posts each payment result here and wants HTTP 204 back. We don't act on it: the invoice is
// only marked paid after our server asks MoMo itself (/v2/gateway/api/query).
export default function handler(req: NextApiRequest, res: NextApiResponse) {
  res.status(204).end();
}
