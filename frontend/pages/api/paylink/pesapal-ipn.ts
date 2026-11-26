import type { NextApiRequest, NextApiResponse } from 'next';

// Pesapal calls this after each payment and expects a JSON acknowledgement. We don't act on it:
// the invoice is only marked paid after our server asks Pesapal itself (GetTransactionStatus).
export default function handler(req: NextApiRequest, res: NextApiResponse) {
  const q = { ...(req.query || {}), ...(typeof req.body === 'object' && req.body ? req.body : {}) } as Record<string, any>;
  res.status(200).json({
    orderNotificationType: String(q.OrderNotificationType || 'IPNCHANGE'),
    orderTrackingId: String(q.OrderTrackingId || ''),
    orderMerchantReference: String(q.OrderMerchantReference || ''),
    status: 200
  });
}
