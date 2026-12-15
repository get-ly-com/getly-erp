import type { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';
import { renderEmail, RenderInput } from '@/lib/reportEmail';
import { noStore } from '@/lib/serverRpc';
import { sameSecret, serverKey } from '@/lib/waServer';
import { wakeKey } from '@/lib/serverKeys';

// POST /api/analytics/schedules/run
// Scheduled report emails. pg_cron runs analytics.schedules_kick() every 5 minutes; when a
// schedule is due (or someone pressed "Send now") it posts here through pg_net with the
// X-Einvoice-Key header. For each claimed run this route:
//   1. asks planning.report_srv_render_data for the numbers, worked out in the database as the
//      person who set the schedule up (their access rules apply),
//   2. renders the email (lib/reportEmail),
//   3. hands it to planning.report_srv_send, which sends it to each recipient through Resend with
//      pg_net, the same path finance reminders use, and logs the run.
// Every planning.report_srv_* function refuses to run without the server key.

export const config = { maxDuration: 60 };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  const key = serverKey('automations');
  const wake = wakeKey();
  if (!key) return res.status(503).json({ error: 'Scheduled emails aren’t switched on for this server yet' });
  const given = String(req.headers['x-einvoice-key'] || '');
  const cron = process.env.CRON_SECRET && sameSecret(String(req.headers.authorization || ''), `Bearer ${process.env.CRON_SECRET}`);
  if (!(given && sameSecret(given, wake)) && !cron) return res.status(403).json({ error: 'Not allowed' });

  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const anon = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !anon) return res.status(503).json({ error: 'The database connection isn’t configured on this server' });
  const db = createClient(url, anon, { auth: { persistSession: false, autoRefreshToken: false } }).schema('planning');
  const call = async <T = any>(name: string, args: Record<string, unknown>): Promise<T> => {
    const { data, error } = await db.rpc(name, { p_key: key, ...args });
    if (error) throw new Error(error.message || 'The database said no');
    return data as T;
  };

  const started = Date.now();
  const done: { run: string; status: string }[] = [];
  try {
    const due = await call<{ run: string; tenant: string }[]>('report_srv_due', { p_limit: 20 });
    for (const item of due || []) {
      if (Date.now() - started > 45000) break;
      try {
        const data = await call<RenderInput | null>('report_srv_render_data', { p_run: item.run });
        if (!data) { done.push({ run: item.run, status: 'failed' }); continue; }
        const email = renderEmail(data);
        const sent = await call<{ status: string }>('report_srv_send', {
          p_run: item.run, p_subject: email.subject, p_html: email.html, p_text: email.text,
          p_attachments: email.attachments.length ? email.attachments : null
        });
        done.push({ run: item.run, status: sent?.status || 'sending' });
      } catch (err: any) {
        await call('report_srv_fail', { p_run: item.run, p_error: err?.message || 'The email couldn’t be made' }).catch(() => undefined);
        done.push({ run: item.run, status: 'failed' });
      }
    }
    return res.status(200).json({ due: (due || []).length, done });
  } catch (err: any) {
    console.error('Scheduled reports failed:', err?.message || err);
    return res.status(500).json({ error: 'Something went wrong. Please try again.' });
  }
}
