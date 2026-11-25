import type { NextApiRequest, NextApiResponse } from 'next';
import { serviceClient } from '@/lib/zatca/server';
import { callerAllowed, mmSrv, settleMomo, validToken } from '@/lib/mobileMoneyFeed';

// MTN MoMo's callback for a request to pay (POST or PUT, unsigned, sent once). Nothing in the body
// is trusted: we ask MoMo for the request's status with the company's own keys and record that.

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST' && req.method !== 'PUT') { res.setHeader('Allow', 'POST, PUT'); return res.status(405).json({ error: 'Use POST' }); }
  const { token, ref } = req.query;
  if (!validToken(token) || typeof ref !== 'string' || !UUID.test(ref)) return res.status(404).json({ error: 'Not found' });
  if (!callerAllowed(req)) return res.status(403).json({ error: 'Not allowed' });
  const db = serviceClient();
  try {
    const ctx = await mmSrv(db, 'mm_srv_hook', { p_token: token });
    if (!ctx || ctx.provider !== 'momo') return res.status(200).json({ ok: true });
    await settleMomo(db, { url_token: token, mode: ctx.mode, config: ctx.config || {}, secrets: ctx.secrets }, ref);
    return res.status(200).json({ ok: true });
  } catch (err: any) {
    // The Check now button and the page's own check pick it up later
    console.error('momo callback failed', err?.message || err);
    return res.status(200).json({ ok: false });
  }
}
