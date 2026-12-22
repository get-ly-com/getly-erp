import type { NextApiRequest, NextApiResponse } from 'next';
import type { AppDomain } from '@/lib/appDomain';
import { LOOKUP_FAILED, TARGET_CNAME, addToVercel, dns, opensErpJoy, pointsHere } from '@/lib/domainConnect';
import { verdict } from '@/lib/domainVerdict';
import { RouteError, limitShared, noGuests, sendError, signedIn } from '@/lib/serverDb';
import { anyServiceKey } from '@/lib/serverKeys';

// POST /api/setup/app-domain  { tenant }   with the signed-in person's token as Bearer
// Looks up the two DNS records of the address the company saved. The domain is added to our hosting only once the secret
// text proves the company controls it. The database takes the result only from a server that holds a service key.
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    noGuests(token);
    const { data, error } = await db.schema('core').rpc('app_domain', { p_tenant: tenant });
    if (error) throw new RouteError(error.message, 403);
    await limitShared(`app-domain:${tenant}`, 10, 60);   // after the database has confirmed who is asking
    const saved = data as AppDomain;
    if (!saved.domain || !saved.proof_name || !saved.proof) throw new RouteError('Save an address first');

    const [cname, a, texts] = await Promise.all([dns(saved.domain, 'CNAME'), dns(saved.domain, 'A'), dns(saved.proof_name, 'TXT')]);
    if (!cname || !a || !texts) throw new RouteError(LOOKUP_FAILED, 503);
    const points = pointsHere(cname, a);
    const vercel = points && texts.includes(saved.proof) ? await addToVercel(saved.domain) : { connected: null, note: '' };
    const connected = vercel.connected ?? (points && await opensErpJoy(saved.domain) ? true : null);
    const v = verdict({ proof: saved.proof, texts, cname, a, points, connected, note: vercel.note, target: TARGET_CNAME });
    const { data: after, error: saveError } = await db.rpc('srv_app_domain_checked', {
      p_key: anyServiceKey(), p_tenant: tenant, p_domain: saved.domain, p_proved: v.proved, p_points: v.points, p_detail: v.detail
    });
    if (saveError) throw new RouteError(saveError.message, 400);
    res.json(after);
  } catch (err) {
    sendError(res, err);
  }
}
