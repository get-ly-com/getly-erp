import type { NextApiRequest, NextApiResponse } from 'next';

// Checks a shop's own domain and connects it to this app.
//   POST /api/shop/domain   { tenant }   with the signed-in person's Supabase token as Bearer
// 1. Asks the database (as that person) which domain the shop saved, so nobody can connect a domain that is not theirs.
// 2. When VERCEL_TOKEN is set, adds the domain to this Vercel project so it gets an HTTPS certificate.
// 3. Looks the domain up in public DNS: a CNAME to cname.vercel-dns.com, or an A record to 76.76.21.21, means it points here.
// The page then saves the result with commerce.set_shop_domain_check.

const SUPABASE_URL = process.env.NEXT_PUBLIC_SUPABASE_URL;
const SUPABASE_KEY = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
const VERCEL_TOKEN = process.env.VERCEL_TOKEN;
const VERCEL_PROJECT = process.env.VERCEL_PROJECT_ID || 'prj_vJRwUttRH7jjyg4k7mQPg1dNsjYp';
const VERCEL_TEAM = process.env.VERCEL_TEAM_ID || 'team_fiKzv2EvZbTQAyE9y8Ay6oI6';
const TARGET_CNAME = 'cname.vercel-dns.com';
const TARGET_A = '76.76.21.21';

async function dns(name: string, type: 'CNAME' | 'A') {
  try {
    const res = await fetch(`https://dns.google/resolve?name=${encodeURIComponent(name)}&type=${type}`, { headers: { accept: 'application/dns-json' } });
    const body: any = await res.json();
    return (body.Answer || []).map((a: any) => String(a.data || '').replace(/\.$/, '').toLowerCase());
  } catch {
    return [] as string[];
  }
}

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

  let connected: boolean | null = null;
  let connectNote = '';
  if (VERCEL_TOKEN) {
    const q = `teamId=${encodeURIComponent(VERCEL_TEAM)}`;
    const head = { Authorization: `Bearer ${VERCEL_TOKEN}`, 'Content-Type': 'application/json' };
    const got = await fetch(`https://api.vercel.com/v9/projects/${VERCEL_PROJECT}/domains/${encodeURIComponent(domain)}?${q}`, { headers: head });
    if (got.status === 404) {
      const add = await fetch(`https://api.vercel.com/v10/projects/${VERCEL_PROJECT}/domains?${q}`, { method: 'POST', headers: head, body: JSON.stringify({ name: domain }) });
      connected = add.ok;
      if (!add.ok) connectNote = ((await add.json().catch(() => ({}))) as any)?.error?.message || 'Could not connect the domain';
    } else {
      connected = got.ok;
    }
  }

  const [cname, a] = await Promise.all([dns(domain, 'CNAME'), dns(domain, 'A')]);
  const points = cname.some((c) => c === TARGET_CNAME || c.endsWith('.vercel-dns.com')) || a.includes(TARGET_A);
  const apex = domain.split('.').length === 2;
  const status = points && connected !== false ? (connected ? 'live' : 'pending') : points ? 'problem' : 'pending';
  const detail = !points
    ? (cname.length || a.length ? `It points to ${[...cname, ...a].join(', ')} right now. Change it to ${apex ? `an A record ${TARGET_A}` : `a CNAME ${TARGET_CNAME}`}.` : 'No DNS record found yet. Changes can take up to an hour.')
    : connected === false ? connectNote
    : connected === null ? 'DNS points here. Get-ly is switching on HTTPS for it.' : 'Connected with HTTPS.';
  return res.status(200).json({ status, detail, cname, a, apex, target: apex ? { type: 'A', value: TARGET_A } : { type: 'CNAME', value: TARGET_CNAME } });
}
