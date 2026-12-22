import type { NextApiRequest, NextApiResponse } from 'next';
import { clientIp, overLimit, userClient } from '@/lib/serverDb';
import { serviceKey } from '@/lib/serverKeys';

// POST /api/security/reset-check { email } -> { allowed }
// Counts one password reset request (migration 8766) before our reset page asks Supabase to send the email.
// Per hour: the company's limit for one email from one address, 3 times that for one email from anywhere, 25 for one address.
// Emails we don't know get the default limit. Fails open: any problem answers allowed true, so nobody is stuck.
// Only covers our page: Supabase can be asked directly, and its own email limits apply there.

const EMAIL = /^[^\s@]{1,200}@[^\s@]{1,118}$/;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  if (await overLimit(req, res, 'reset-check', 30, 60)) return;

  const key = serviceKey('guard');
  const email = String(req.body?.email || '').trim().toLowerCase();
  if (!key || !EMAIL.test(email)) return res.status(200).json({ allowed: true });

  try {
    const { data, error } = await userClient('').rpc('guard_reset_check', {
      p_key: key, p_email: email, p_ip: clientIp(req).slice(0, 45) || null
    });
    return res.status(200).json({ allowed: error || !data ? true : data.allowed !== false });
  } catch {
    return res.status(200).json({ allowed: true });
  }
}
