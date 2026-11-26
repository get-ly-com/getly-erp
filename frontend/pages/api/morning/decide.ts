import type { NextApiRequest, NextApiResponse } from 'next';
import { esc, fmt, readLink } from '@/lib/morning';
import { noStore } from '@/lib/serverRpc';
import { serverKey } from '@/lib/waServer';

// GET  /api/morning/decide?k=<signed>  shows what the link will do, with one button.
// POST /api/morning/decide  (k in the form)  carries it out: planning.morning_srv_decide checks the
//      person is still an owner/manager, marks the link used, and calls planning.decide_agent as them.
// The GET never changes anything, so mail scanners that open links can't approve by accident.

const page = (title: string, body: string, tone: 'ok' | 'bad' | 'plain' = 'plain') => `<!doctype html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex"><title>${esc(title)}</title>
<style>body{margin:0;background:#f6f7f9;font-family:-apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif;color:#1f2328}
main{max-width:440px;margin:48px auto;padding:24px;background:#fff;border:1px solid #e4e7ec;border-radius:12px}
h1{font-size:19px;margin:0 0 8px;color:${tone === 'ok' ? '#067647' : tone === 'bad' ? '#b42318' : '#1f2328'}}p{font-size:14px;line-height:1.5;color:#475467}
button{font:inherit;font-weight:600;font-size:15px;padding:12px 20px;border-radius:8px;border:0;width:100%;cursor:pointer;color:#fff}
a{color:#475467}</style></head><body><main>${body}</main></body></html>`;

async function rpc(name: string, args: Record<string, unknown>) {
  const base = (process.env.NEXT_PUBLIC_SUPABASE_URL || '').replace(/\/+$/, '');
  const anon = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '';
  const r = await fetch(`${base}/rest/v1/rpc/${name}`, {
    method: 'POST',
    headers: { apikey: anon, Authorization: `Bearer ${anon}`, 'Content-Type': 'application/json', 'Content-Profile': 'planning', 'Accept-Profile': 'planning' },
    body: JSON.stringify(args), signal: AbortSignal.timeout(15000)
  });
  const json = await r.json().catch(() => null);
  if (!r.ok) throw new Error(json?.code === 'P0001' || json?.code === '42501' ? json.message : 'That didn’t work. Please try again.');
  return json;
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  res.setHeader('Content-Type', 'text/html; charset=utf-8');
  res.setHeader('Referrer-Policy', 'no-referrer');
  const k = String((req.method === 'POST' ? req.body?.k : req.query.k) || '');
  const link = readLink(k);
  if (link.ok === false) return res.status(400).send(page('Link not valid', `<h1>That link doesn’t work</h1><p>${esc(link.error)}</p>`, 'bad'));
  const key = serverKey();
  if (!key) return res.status(503).send(page('Not set up', '<h1>Not switched on</h1><p>This server can’t act on links yet.</p>', 'bad'));
  const c = link.claims;
  const verb = c.a ? 'Approve' : 'Reject';

  try {
    if (req.method === 'POST') {
      const result = await rpc('morning_srv_decide', { p_key: key, p_jti: c.j, p_tenant: c.t, p_user: c.u, p_proposal: c.p, p_approve: !!c.a });
      const failed = result?.status === 'blocked' || result?.status === 'failed' || !!result?.result?.error;
      const msg = failed ? (result?.result?.error || 'It couldn’t be carried out.') : result?.result?.message || result?.message || (c.a ? 'Approved and carried out.' : 'Rejected.');
      const head = failed ? (c.a ? 'Approved, but it didn’t go through' : 'Not rejected') : (c.a ? 'Approved' : 'Rejected');
      return res.status(200).send(page('Done', `<h1>${head}</h1><p>${esc(msg)}</p><p><a href="/dashboard/brain/agents">Open Get-ly</a></p>`, failed ? 'bad' : 'ok'));
    }
    if (req.method !== 'GET') { res.setHeader('Allow', 'GET, POST'); return res.status(405).send(page('Not allowed', '<h1>Not allowed</h1>')); }
    const p = await rpc('morning_srv_proposal', { p_key: key, p_tenant: c.t, p_proposal: c.p });
    if (!p) return res.status(404).send(page('Not found', '<h1>Not found</h1><p>This proposal no longer exists.</p>', 'bad'));
    if (p.status !== 'pending') return res.status(200).send(page('Already decided', `<h1>Already ${esc(p.status)}</h1><p>${esc(p.title)}</p><p><a href="/dashboard/brain/agents">Open Get-ly</a></p>`));
    return res.status(200).send(page(`${verb}: ${p.title}`, `<p style="margin:0;font-size:12px">${esc(p.company)}</p>
      <h1>${esc(p.title)}</h1>${p.total ? `<p><b>${esc(fmt(p.total, p.currency || 'USD'))}</b></p>` : ''}<p>${esc(p.summary)}</p>
      <form method="post"><input type="hidden" name="k" value="${esc(k)}"><button style="background:${c.a ? '#067647' : '#b42318'}">${verb}</button></form>
      <p style="font-size:12px">This link works once. <a href="/dashboard/brain/agents">Review it in Get-ly instead</a></p>`));
  } catch (err: any) {
    return res.status(400).send(page('Couldn’t do that', `<h1>Couldn’t do that</h1><p>${esc(err?.message || 'Please try again.')}</p><p><a href="/dashboard/brain/agents">Open Get-ly</a></p>`, 'bad'));
  }
}
