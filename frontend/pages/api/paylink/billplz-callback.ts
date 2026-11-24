import type { NextApiRequest, NextApiResponse } from 'next';

// Billplz requires a callback URL on every bill and posts the result here. We don't act on it: the
// invoice is only marked paid after our server asks Billplz itself (GET /bills/:id).
export default function handler(req: NextApiRequest, res: NextApiResponse) {
  res.status(200).json({ received: true });
}
