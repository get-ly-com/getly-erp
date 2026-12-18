import type { NextApiRequest, NextApiResponse } from 'next';
import { clientIp, overLimit, tokenOf, userClient } from '@/lib/serverDb';
import { serviceKey } from '@/lib/serverKeys';
import { loginVerdict, sessionIdOf } from '@/lib/loginRules';

// POST /api/security/login-event { email, success }
// Records one sign-in attempt for Threat watch (grc.threat_login_record, migration 8600). The address, country,
// city and rough position come from this server's own request headers, never from the body. A successful
// sign-in must carry the new session's token, so the user id is the one Supabase vouches for. Failed sign-ins
// only name an email (there is no session yet); they are rate limited per address.
// Never blocks sign-in on its own errors: every problem answers 200 with recorded false.
//
// Login rules (migration 8650): after a successful sign-in this also asks grc.login_rules_srv_enforce whether the
// company's rules allow this sign-in, using the same server-side address and country (never the body). The answer
// comes back as { rules: { decision } }; on "block" the database has already ended the session and the page signs
// the person out and says why. FAIL OPEN: if that check errors, the answer is "allow" and the error is logged, so
// an outage can never lock everyone out.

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
    const ip = clientIp(req).slice(0, 45) || null;
    const knownCountry = /^[A-Z]{2}$/.test(country) ? country : null;
    const userAgent = header(req, 'user-agent').slice(0, 300) || null;
    const db = userClient('');
    const { error } = await db.schema('grc').rpc('threat_login_record', {
      p_key: key,
      p_email: success ? null : email,
      p_user: userId,
      p_success: success,
      p_ip: ip,
      p_country: knownCountry,
      p_city: decodeCity(header(req, 'x-vercel-ip-city')),
      p_latitude: coordinate(header(req, 'x-vercel-ip-latitude'), 90),
      p_longitude: coordinate(header(req, 'x-vercel-ip-longitude'), 180),
      p_user_agent: userAgent,
      p_reason: success ? null : 'Wrong email or password'
    });
    if (!success || !userId) return res.status(200).json({ recorded: !error });

    let rules = loginVerdict(null, 'not checked');
    try {
      const check = await db.schema('grc').rpc('login_rules_srv_enforce', {
        p_key: key, p_user: userId, p_ip: ip, p_country: knownCountry, p_user_agent: userAgent,
        p_session: sessionIdOf(tokenOf(req))
      });
      rules = loginVerdict(check.data, check.error);
      if (check.error) console.error('login rules check failed, letting sign-in through:', check.error.message);
    } catch (err) {
      console.error('login rules check failed, letting sign-in through:', (err as Error)?.message);
    }
    return res.status(200).json({ recorded: !error, rules: { decision: rules.decision } });
  } catch {
    return res.status(200).json({ recorded: false });
  }
}
