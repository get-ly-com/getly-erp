import type { NextApiRequest, NextApiResponse } from 'next';
import { clientIp, overLimit, tokenOf, userClient } from '@/lib/serverDb';
import { serviceKey } from '@/lib/serverKeys';

// POST /api/security/login-event { email, success }
// Records one sign-in attempt for Threat watch via public.guard_login_record (8765; it calls grc.threat_login_record
// from 8600, which signed-out visitors could not reach, and raises the repeated-failure alert). The address, country,
// city and rough position come from this server's own request headers, never from the body. A successful
// sign-in must carry the new session's token, so the user id is the one Supabase vouches for. Failed sign-ins
// only name an email (there is no session yet); they are rate limited per address.
// Never blocks sign-in: every problem answers 200 with recorded false.

const EMAIL = /^[^\s@]{1,200}@[^\s@]{1,118}$/;

const header = (req: NextApiRequest, name: string) => {
  const raw = req.headers[name];
  return String(Array.isArray(raw) ? raw[0] : raw || '').trim();
};

const coordinate = (value: string, max: number) => {
  const n = Number(value);
  return value !== '' && Number.isFinite(n) && Math.abs(n) <= max ? n : null;
};

const decodeCity = (value: string) => {
  try { return decodeURIComponent(value).slice(0, 120) || null; } catch { return null; }
};

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  if (await overLimit(req, res, 'login-event', 30, 60)) return;

  const key = serviceKey('guard');
  if (!key) return res.status(200).json({ recorded: false });

  const success = req.body?.success === true;
  const email = String(req.body?.email || '').trim().toLowerCase();
  let userId: string | null = null;

  try {
    if (success) {
      const token = tokenOf(req);
      if (!token) return res.status(200).json({ recorded: false });
      const { data, error } = await userClient(token).auth.getUser(token);
      if (error || !data.user) return res.status(200).json({ recorded: false });
      userId = data.user.id;
    } else if (!EMAIL.test(email)) {
      return res.status(200).json({ recorded: false });
    }

    const country = header(req, 'x-vercel-ip-country').toUpperCase();
    const { error } = await userClient('').rpc('guard_login_record', {
      p_key: key,
      p_email: success ? null : email,
      p_user: userId,
      p_success: success,
      p_ip: clientIp(req).slice(0, 45) || null,
      p_country: /^[A-Z]{2}$/.test(country) ? country : null,
      p_city: decodeCity(header(req, 'x-vercel-ip-city')),
      p_latitude: coordinate(header(req, 'x-vercel-ip-latitude'), 90),
      p_longitude: coordinate(header(req, 'x-vercel-ip-longitude'), 180),
      p_user_agent: header(req, 'user-agent').slice(0, 300) || null,
      p_reason: success ? null : 'Wrong email or password'
    });
    return res.status(200).json({ recorded: !error });
  } catch {
    return res.status(200).json({ recorded: false });
  }
}
