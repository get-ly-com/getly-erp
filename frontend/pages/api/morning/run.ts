import type { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';
import { type MorningData, type MorningExtra, linksFor, nothingToSay, renderMorning, whatsappText, writeNote } from '@/lib/morning';
import { aiForServer, aiIfOn } from '@/lib/aiGate';
import { RouteError, appOrigin, call as pcall, limit, sendError, signedIn, subOf } from '@/lib/serverDb';
import { noStore } from '@/lib/serverRpc';
import { GRAPH_VERSION, sameSecret, serverKey } from '@/lib/waServer';
import { wakeKey } from '@/lib/serverKeys';

// POST /api/morning/run
// Three callers:
//   * pg_cron, every 15 minutes, through planning.morning_kick(): header X-Einvoice-Key. Claims who
//     is due (their send time has passed today in their time zone), builds and sends each summary.
//   * Vercel cron with Authorization: Bearer CRON_SECRET: same as above.
//   * Anyone signed in to the company: { tenant, mode: 'preview' } returns the email (with live signed
//     approve/reject links) without sending; { tenant, mode: 'send' } sends it to them now.

export const config = { maxDuration: 60 };

// A person who is claimed but not reached in time would get no email that day, so each worker claims one
// person at a time and stops early enough to finish the last one, AI wording included
const WORKERS = 4;
const STOP_CLAIMING_MS = 25000;
// An empty claim can mean "that person has left the company", so try a few more times before stopping
const EMPTY_CLAIMS = 3;
type Due = { run: string; tenant: string; user: string; whatsapp: boolean; phone: string | null };

const origin = (req: NextApiRequest) => (process.env.APP_ORIGIN || '').replace(/\/+$/, '') || appOrigin(req);

async function sendWhatsapp(phone: string, body: string) {
  // Behind MORNING_WHATSAPP=1. Free-form text only reaches people who messaged the business in the
  // last 24 hours; outside that Meta needs an approved template (MORNING_WHATSAPP_TEMPLATE).
  const token = process.env.WHATSAPP_TOKEN, from = process.env.WHATSAPP_PHONE_NUMBER_ID;
  if (process.env.MORNING_WHATSAPP !== '1' || !token || !from) return false;
  const template = process.env.MORNING_WHATSAPP_TEMPLATE;
  const payload = template
    ? { messaging_product: 'whatsapp', to: phone.replace(/^\+/, ''), type: 'template', template: { name: template, language: { code: 'en' }, components: [{ type: 'body', parameters: [{ type: 'text', text: body.slice(0, 900) }] }] } }
    : { messaging_product: 'whatsapp', to: phone.replace(/^\+/, ''), type: 'text', text: { body } };
  const r = await fetch(`https://graph.facebook.com/${GRAPH_VERSION}/${from}/messages`, {
    method: 'POST', headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(payload), signal: AbortSignal.timeout(10000)
  }).catch(() => null);
  return !!r?.ok;
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  const key = serverKey('automations');
  const wake = wakeKey();
  const given = String(req.headers['x-einvoice-key'] || '');
  const cron = !!process.env.CRON_SECRET && sameSecret(String(req.headers.authorization || ''), `Bearer ${process.env.CRON_SECRET}`);
  const site = origin(req);

  try {
    // ---- Signed-in: preview or send to me now ----
    if (!given && !cron) {
      const { token, tenant, db } = signedIn(req);
      limit(`morning:${subOf(token)}`, 10);
      const data = await pcall<MorningData>(db, 'morning_preview_data', { p_tenant: tenant });
      if (data.blocked) throw new RouteError(data.blocked, 403);
      // Yesterday and the week ahead (migration 1608); left out if it isn't there or fails
      const extra = data.scope === 'personal' ? null : await pcall<MorningExtra>(db, 'morning_yesterday', { p_tenant: tenant }).catch(() => null);
      // AI wording only when the company opted in (Settings → AI); otherwise the rule-based paragraph
      const note = await writeNote(data, extra, await aiIfOn(db, tenant, 'morning_note'));
      const email = renderMorning(data, note.text, linksFor(data, site), site, extra);
      if (req.body?.mode !== 'send') return res.status(200).json({ ...email, ai: note.ai, data });
      if (!key) throw new RouteError('Email sending isn’t switched on for this server yet', 503);
      const srv = createClient(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!, { auth: { persistSession: false } }).schema('planning');
      const { data: due, error } = await srv.rpc('morning_srv_due', { p_key: key, p_limit: 1, p_tenant: tenant, p_user: data.user });
      if (error || !due?.[0]) throw new RouteError('Save your morning email settings first', 400);
      const sent = await srv.rpc('morning_srv_send', { p_key: key, p_run: due[0].run, p_subject: email.subject, p_html: email.html, p_text: email.text, p_channel: 'email' });
      if (sent.error) throw new RouteError(sent.error.message, 400);
      return res.status(200).json({ status: sent.data?.status || 'sending' });
    }

    // ---- Server: everyone who is due ----
    if (!key) return res.status(503).json({ error: 'Morning summaries aren’t switched on for this server yet' });
    if (!cron && !sameSecret(given, wake)) return res.status(403).json({ error: 'Not allowed' });
    const db = createClient(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!, { auth: { persistSession: false, autoRefreshToken: false } }).schema('planning');
    const rpc = async <T = any>(name: string, args: Record<string, unknown>): Promise<T> => {
      const { data, error } = await db.rpc(name, { p_key: key, ...args });
      if (error) throw new Error(error.message || 'The database said no');
      return data as T;
    };
    const started = Date.now();
    const done: { run: string; status: string }[] = [];
    const makeAndSend = async (item: Due) => {
      const data = await rpc<MorningData>('morning_srv_data', { p_tenant: item.tenant, p_user: item.user });
      if (data.blocked || nothingToSay(data)) {
        await rpc('morning_srv_skip', { p_run: item.run, p_reason: data.blocked || null });
        return 'skipped';
      }
      const personal = data.scope === 'personal';
      const extra = personal ? null : await rpc<MorningExtra>('morning_srv_yesterday', { p_tenant: item.tenant, p_user: item.user }).catch(() => null);
      const note = await writeNote(data, extra, personal ? null : await aiForServer(item.tenant, 'morning_note'));
      const email = renderMorning(data, note.text, linksFor(data, site), site, extra);
      const wa = item.whatsapp && item.phone ? await sendWhatsapp(item.phone, whatsappText(data, note.text, site)) : false;
      const sent = await rpc<{ status: string }>('morning_srv_send', { p_run: item.run, p_subject: email.subject, p_html: email.html, p_text: email.text, p_channel: wa ? 'email+whatsapp' : 'email' });
      return sent?.status || 'sending';
    };
    const worker = async () => {
      let empty = 0;
      while (empty < EMPTY_CLAIMS && Date.now() - started < STOP_CLAIMING_MS) {
        const [item] = (await rpc<Due[]>('morning_srv_due', { p_limit: 1 })) || [];
        if (!item) { empty += 1; continue; }
        try {
          done.push({ run: item.run, status: await makeAndSend(item) });
        } catch (err: any) {
          await rpc('morning_srv_fail', { p_run: item.run, p_error: err?.message || 'The email couldn’t be made' }).catch(() => undefined);
          done.push({ run: item.run, status: 'failed' });
        }
      }
    };
    // Every worker finishes before the answer goes back: the server may stop as soon as it is sent
    const ended = await Promise.allSettled(Array.from({ length: WORKERS }, worker));
    const broken = ended.find((w): w is PromiseRejectedResult => w.status === 'rejected');
    if (broken && !done.length) throw broken.reason;
    return res.status(200).json({ due: done.length, done });
  } catch (err) {
    return sendError(res, err);
  }
}
