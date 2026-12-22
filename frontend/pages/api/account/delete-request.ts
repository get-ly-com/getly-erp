import type { NextApiRequest, NextApiResponse } from 'next';
import { serverRpc } from '@/lib/serverRpc';

// Public "delete my account" form (/delete-account).
// Emails a one-time confirmation link to the account's address (migration 1010). Always answers the same,
// so it never tells anyone whether an email has a ErpJoy account. Accepts JSON (fetch) or a plain form post.

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return res.status(405).end();
  }
  const isForm = String(req.headers['content-type'] || '').includes('application/x-www-form-urlencoded');
  const email = String((req.body && typeof req.body === 'object' ? req.body.email : '') || '').trim().slice(0, 300);
  if (!email) return res.status(400).json({ error: 'Type the email you sign in with' });

  const result = await serverRpc('account_deletion_request', { p_email: email });
  if (isForm) {
    res.setHeader('Location', `/delete-account?${result.ok ? 'sent=1' : 'error=1'}`);
    return res.status(303).end();
  }
  if (!result.ok) return res.status(result.status).json({ error: result.error });
  return res.status(200).json({ ok: true });
}
