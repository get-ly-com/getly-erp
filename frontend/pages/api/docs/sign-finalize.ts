import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';
import { serviceKey } from '@/lib/serverKeys';

// POST /api/docs/sign-finalize { tenant, request }
// Makes the signed copy and certificate of completion again for a finished request whose copy failed.
// The person must be able to open the request (docs.sign_get checks that); the rebuild itself runs in the Supabase
// Edge Function "esign", which only accepts it with ErpJoy's documents key (SERVER_KEY_DOCS).

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    limit(`sign-finalize:${subOf(token) || token.slice(-16)}`, 6);
    const request = String(req.body?.request || '');
    if (!UUID.test(request)) throw new RouteError('Request not found');
    const key = serviceKey('docs');
    if (!key) throw new RouteError('Signed copies can’t be made on this server yet', 503);
    const { data: detail, error } = await db.schema('docs').rpc('sign_get', { p_tenant: tenant, p_request: request });
    if (error || !detail) throw new RouteError(error?.message || 'Request not found', 404);
    if (detail.status !== 'completed') throw new RouteError('Everyone has to sign first');
    if (detail.final_document_id) return res.status(200).json({ ok: true, already: true });
    const out = await fetch(`${process.env.NEXT_PUBLIC_SUPABASE_URL}/functions/v1/esign`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', apikey: String(process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '') },
      body: JSON.stringify({ action: 'finalize', request, key })
    });
    const body = await out.json().catch(() => ({}));
    if (!out.ok) throw new RouteError(body.error || 'The signed copy could not be made', 502);
    return res.status(200).json({ ok: true, ...body });
  } catch (err) {
    sendError(res, err);
  }
}
