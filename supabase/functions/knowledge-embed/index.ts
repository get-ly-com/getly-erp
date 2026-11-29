// knowledge-embed (migration 3080): embeddings for meaning-based search, made with the gte-small model that
// runs inside Supabase's edge runtime. No outside AI provider sees the text and nothing is charged.
//
//   { mode: 'query', text }  signed-in user (Authorization: Bearer <their token>) -> { embedding: "[...]" }
//   { mode: 'index' }        cron only (x-embed-secret) -> embeds waiting pieces of core.knowledge_chunks
import { createClient } from 'jsr:@supabase/supabase-js@2';

declare const Supabase: any;
const model = new Supabase.ai.Session('gte-small');
const URL_ = Deno.env.get('SUPABASE_URL')!;
const SERVICE = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const ANON = Deno.env.get('SUPABASE_ANON_KEY')!;

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS'
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

async function embed(text: string): Promise<string> {
  const out = await model.run(text, { mean_pool: true, normalize: true });
  return `[${Array.from(out as number[]).map((n) => Number(n).toFixed(6)).join(',')}]`;
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ error: 'POST only' }, 405);
  let body: any = {};
  try { body = await req.json(); } catch { return json({ error: 'Send JSON' }, 400); }

  if (body.mode === 'query' && req.headers.get('x-embed-secret')) {
    // Operator check (cron secret): lets the team test search quality without a user sign-in
    const db = createClient(URL_, SERVICE, { auth: { persistSession: false } }).schema('core');
    const ok = await db.rpc('knowledge_embed_check', { p_secret: req.headers.get('x-embed-secret') });
    if (ok.error || ok.data !== true) return json({ error: 'Not allowed' }, 401);
    const text = String(body.text || '').trim().slice(0, 500);
    if (text.length < 2) return json({ error: 'Type at least 2 characters' }, 400);
    return json({ embedding: await embed(text) });
  }

  if (body.mode === 'query') {
    const token = (req.headers.get('Authorization') || '').replace(/^Bearer\s+/i, '');
    if (!token) return json({ error: 'Sign in first' }, 401);
    const user = await createClient(URL_, ANON).auth.getUser(token);
    if (user.error || !user.data?.user) return json({ error: 'Sign in first' }, 401);
    const text = String(body.text || '').trim().slice(0, 500);
    if (text.length < 2) return json({ error: 'Type at least 2 characters' }, 400);
    return json({ embedding: await embed(text) });
  }

  if (body.mode === 'index') {
    const secret = req.headers.get('x-embed-secret') || '';
    if (!secret) return json({ error: 'Not allowed' }, 401);
    const db = createClient(URL_, SERVICE, { auth: { persistSession: false } }).schema('core');
    // Edge functions get ~2s of CPU per request, so embed one piece at a time, save it, and stop early;
    // the cron job calls again every minute (several calls at once) until the queue is empty.
    const started = Date.now();
    let done = 0;
    while (Date.now() - started < 900) {
      const q = await db.rpc('knowledge_embed_queue', { p_secret: secret, p_limit: 1, p_lane: Number(body.lane || 0), p_lanes: Number(body.lanes || 1) });
      if (q.error) return json({ error: q.error.message, done }, q.error.message.includes('Not allowed') ? 401 : 500);
      const it = ((q.data || []) as any[])[0];
      if (!it) break;
      const s = await db.rpc('knowledge_embed_save', { p_secret: secret, p_items: [{ source: it.source, source_id: it.source_id, chunk_no: it.chunk_no, doc_hash: it.doc_hash, embedding: await embed(it.content) }] });
      if (s.error) return json({ error: s.error.message, done }, 500);
      done += 1;
      if (!s.data) break; // record changed underneath; next tick re-cuts it
    }
    return json({ done });
  }

  return json({ error: 'Unknown mode' }, 400);
});
