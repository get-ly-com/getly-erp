import type { NextApiRequest, NextApiResponse } from 'next';
import { clientIp, overLimit, userClient } from '@/lib/serverDb';
import { serviceKey } from '@/lib/serverKeys';

// POST /api/security/login-check { email } -> { locked, minutes }
// Speed bump for the login page (migration 8765): after 10 wrong passwords for this email from this address in
// 15 minutes, the page waits 15 minutes from the last one. The address comes from this server, never the body.
// Not a real lockout: Supabase sign-in can be reached directly. Fails open: any problem answers locked false.

const EMAIL = /^[^\s@]{1,200}@[^\s@]{1,118}$/;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  if (await overLimit(req, res, 'login-check', 30, 60)) return;

  const key = serviceKey('guard');
  const email = String(req.body?.email || '').trim().toLowerCase();
  if (!key || !EMAIL.test(email)) return res.status(200).json({ locked: false });

  try {
    const { data, error } = await userClient('').rpc('guard_login_check', {
      p_key: key, p_email: email, p_ip: clientIp(req).slice(0, 45) || null
    });
    if (error || !data) return res.status(200).json({ locked: false });
    return res.status(200).json({ locked: data.locked === true, minutes: data.minutes ?? null });
  } catch {
    return res.status(200).json({ locked: false });
  }
}
