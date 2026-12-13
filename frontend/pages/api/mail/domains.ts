import type { NextApiRequest, NextApiResponse } from 'next';
import { RelayError, relayAuthorized, verifyLogin } from '@/lib/mailRelay';

// Stands in for Resend's GET /domains in the daily key check (platform.email_key_probe) and the status page.
// With the relay key it checks the SMTP login; without one it only says whether the route is up.
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET') return res.status(405).json({ message: 'Method not allowed' });
  if (!req.headers.authorization) return res.status(200).json({ data: [], service: 'up' });
  if (!relayAuthorized(req)) return res.status(401).json({ message: 'API key is invalid' });
  try {
    await verifyLogin();
    return res.status(200).json({ data: [], smtp: 'ok' });
  } catch (err: any) {
    const status = err instanceof RelayError ? err.status : 500;
    return res.status(status).json({ message: String(err?.message || 'SMTP check failed').slice(0, 500) });
  }
}
