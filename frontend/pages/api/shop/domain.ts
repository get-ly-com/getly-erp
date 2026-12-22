import type { NextApiRequest, NextApiResponse } from 'next';
import { LOOKUP_FAILED, TARGET_A, TARGET_CNAME, addToVercel, dns, pointsHere } from '@/lib/domainConnect';

// Checks a shop's own domain and connects it to this app.
//   POST /api/shop/domain   { tenant }   with the signed-in person's Supabase token as Bearer
// 1. Asks the database (as that person) which domain the shop saved, so nobody can connect a domain that is not theirs.
// 2. When VERCEL_TOKEN is set, adds the domain to this Vercel project so it gets an HTTPS certificate.
// 3. Looks the domain up in public DNS: a CNAME to cname.vercel-dns.com, or an A record to 76.76.21.21, means it points here.
// The page then saves the result with commerce.set_shop_domain_check.

const SUPABASE_URL = process.env.NEXT_PUBLIC_SUPABASE_URL;
const SUPABASE_KEY = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return res.status(405).json({ error: 'Use POST' });
  }
  const auth = String(req.headers.authorization || '');
  const tenant = String((req.body && req.body.tenant) || '');
  if (!/^Bearer\s+\S+$/.test(auth) || !/^[0-9a-f-]{36}$/i.test(tenant)) return res.status(401).json({ error: 'Sign in again' });

  // The saved domain, read as the signed-in person (the database checks they belong to this company)
  const saved = await fetch(`${SUPABASE_URL}/rest/v1/rpc/get_shop_domain`, {
    method: 'POST',
    headers: { apikey: SUPABASE_KEY || '', Authorization: auth, 'Content-Type': 'application/json', 'Content-Profile': 'commerce' },
    body: JSON.stringify({ p_tenant: tenant })
  });
  if (!saved.ok) return res.status(403).json({ error: 'You can’t see this shop' });
  const info: any = await saved.json();
  const domain = String(info?.domain || '');
  if (!domain) return res.status(400).json({ error: 'Save a domain first' });

  const { connected, note: connectNote } = await addToVercel(domain);
  const [cname, a] = await Promise.all([dns(domain, 'CNAME'), dns(domain, 'A')]);
  if (!cname || !a) return res.status(503).json({ error: LOOKUP_FAILED });
  const points = pointsHere(cname, a);
  const apex = domain.split('.').length === 2;
  const status = points && connected !== false ? (connected ? 'live' : 'pending') : points ? 'problem' : 'pending';
  const detail = !points
    ? (cname.length || a.length ? `It points to ${[...cname, ...a].join(', ')} right now. Change it to ${apex ? `an A record ${TARGET_A}` : `a CNAME ${TARGET_CNAME}`}.` : 'No DNS record found yet. Changes can take up to an hour.')
    : connected === false ? connectNote
    : connected === null ? 'DNS points here. ErpJoy is switching on HTTPS for it.' : 'Connected with HTTPS.';
  return res.status(200).json({ status, detail, cname, a, apex, target: apex ? { type: 'A', value: TARGET_A } : { type: 'CNAME', value: TARGET_CNAME } });
}
