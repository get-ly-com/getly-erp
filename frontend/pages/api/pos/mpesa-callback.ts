import type { NextApiRequest, NextApiResponse } from 'next';

// Safaricom calls this after an STK push. The till already learns the result by asking M-Pesa
// (stkpushquery), so nothing is trusted or stored from this unsigned call; it only needs a 200.
export default function handler(_req: NextApiRequest, res: NextApiResponse) {
  res.status(200).json({ ResultCode: 0, ResultDesc: 'Accepted' });
}
