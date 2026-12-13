import type { NextApiRequest, NextApiResponse } from 'next';
import { RelayError, relayAuthorized, sendBatch } from '@/lib/mailRelay';

export const config = { maxDuration: 60, api: { bodyParser: { sizeLimit: '10mb' } } };

// Resend-compatible batch send: POST [message, ...] -> { data: [{ id }, ...] } in the same order
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ message: 'Method not allowed' });
  if (!relayAuthorized(req)) return res.status(401).json({ message: 'API key is invalid' });
  try {
    return res.status(200).json(await sendBatch(req.body));
  } catch (err: any) {
    const status = err instanceof RelayError ? err.status : 500;
    return res.status(status).json({ message: String(err?.message || 'Batch failed').slice(0, 500) });
  }
}
