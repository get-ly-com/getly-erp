import type { NextApiRequest, NextApiResponse } from 'next';
import { RelayError, relayAuthorized, sendOne } from '@/lib/mailRelay';

export const config = { api: { bodyParser: { sizeLimit: '10mb' } } };

// Resend-compatible single send: POST { from, to, subject, text|html, reply_to?, headers?, attachments? } -> { id }
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ message: 'Method not allowed' });
  if (!relayAuthorized(req)) return res.status(401).json({ message: 'API key is invalid' });
  try {
    return res.status(200).json(await sendOne(req.body));
  } catch (err: any) {
    const status = err instanceof RelayError ? err.status : 500;
    return res.status(status).json({ message: String(err?.message || 'Send failed').slice(0, 500) });
  }
}
