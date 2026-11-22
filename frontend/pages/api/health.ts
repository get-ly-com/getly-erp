import type { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';

// Health check for the public status page (migration 892). The database's status-health-check job calls this every
// 5 minutes. Answering at all means the app is up; "database" says whether the app could run a small query
// (public.status_ping) within 5 seconds. It always answers 200 so the app and the database are judged separately.
// No secrets, no company data: only up or down and how long the query took.
export default async function health(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'GET' && req.method !== 'HEAD') {
    res.setHeader('Allow', 'GET, HEAD');
    return res.status(405).json({ error: 'Use GET' });
  }

  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  let database: 'up' | 'down' = 'down';
  let databaseMs: number | null = null;

  if (url && key) {
    const started = Date.now();
    const abort = new AbortController();
    const timer = setTimeout(() => abort.abort(), 5000);
    try {
      const db = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
      const { data, error } = await db.rpc('status_ping').abortSignal(abort.signal);
      if (!error && (data as any)?.ok === true) database = 'up';
    } catch {
      database = 'down';
    } finally {
      clearTimeout(timer);
      databaseMs = Date.now() - started;
    }
  }

  res.status(200).json({
    status: database === 'up' ? 'ok' : 'degraded',
    app: 'up',
    database,
    database_ms: databaseMs,
    at: new Date().toISOString()
  });
}
