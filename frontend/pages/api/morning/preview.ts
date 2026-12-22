import type { NextApiRequest, NextApiResponse } from 'next';
import { MorningData, linksFor, renderMorning, writeNote } from '@/lib/morning';
import { appOrigin } from '@/lib/serverDb';
import { noStore } from '@/lib/serverRpc';
import { sameSecret, serverKey } from '@/lib/waServer';
import { wakeKey } from '@/lib/serverKeys';

// GET /api/morning/preview?tenant=<id>&user=<id>
// Renders one person's morning email as a web page without sending it, for support and local
// testing. Needs the server key (X-Einvoice-Key header), or runs freely only in `next dev`.

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  const key = serverKey('automations');
  const wake = wakeKey();
  const dev = process.env.NODE_ENV === 'development';
  const given = String(req.headers['x-einvoice-key'] || '');
  if (!key || (!dev && !sameSecret(given, wake))) return res.status(403).json({ error: 'Not allowed' });
  const base = (process.env.NEXT_PUBLIC_SUPABASE_URL || '').replace(/\/+$/, '');
  const anon = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '';
  const r = await fetch(`${base}/rest/v1/rpc/morning_srv_data`, {
    method: 'POST',
    headers: { apikey: anon, Authorization: `Bearer ${anon}`, 'Content-Type': 'application/json', 'Content-Profile': 'planning' },
    body: JSON.stringify({ p_key: key, p_tenant: String(req.query.tenant || ''), p_user: String(req.query.user || '') })
  });
  const data = (await r.json().catch(() => null)) as MorningData | null;
  if (!r.ok || !data) return res.status(400).json({ error: (data as any)?.message || 'Couldn’t build the summary' });
  if (data.blocked) return res.status(403).json({ error: data.blocked });
  const site = (process.env.APP_ORIGIN || '').replace(/\/+$/, '') || appOrigin(req);
  const note = await writeNote(data); // support preview: rule-based opening only, no AI
  const email = renderMorning(data, note.text, linksFor(data, site), site);
  if (req.query.format === 'json') return res.status(200).json({ ...email, ai: note.ai });
  res.setHeader('Content-Type', 'text/html; charset=utf-8');
  return res.status(200).send(email.html.replace('<body', `<head><title>${email.subject.replace(/</g, '')}</title></head><body`));
}
