import type { NextApiRequest, NextApiResponse } from 'next';
import { serverRpc } from '@/lib/serverRpc';

// The emailed link's "Yes, delete my account" button. Files the deletion request with Get-ly (migration 1010).
// POST only, so email scanners that open links can never confirm on someone's behalf.
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return res.status(405).end();
  }
  const token = String((req.body && typeof req.body === 'object' ? req.body.token : '') || '').trim();
  if (!/^[0-9a-f]{64}$/.test(token)) return res.status(400).json({ error: 'This link isn’t complete. Open it straight from the email.' });
  const result = await serverRpc<{ ok: boolean; already: boolean; number: number }>('account_deletion_confirm', { p_token: token });
  if (!result.ok) return res.status(result.status).json({ error: result.error });
  return res.status(200).json(result.data);
}
