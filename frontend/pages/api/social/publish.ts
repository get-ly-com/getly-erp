import type { NextApiRequest, NextApiResponse } from 'next';
import { NetError } from '@/lib/socialNetworks';
import { ALL_NETWORKS, followUp, publish } from '@/lib/socialDispatch';
import { type Srv, freshConn, fromScheduler, srvClient } from '@/lib/socialServer';
import { noStore } from '@/lib/serverRpc';

// POST /api/social/publish
// pg_cron runs social.publish_kick() every 5 minutes; when a scheduled post or a follow-up is due on a
// connected account it posts here with the server key. Each claimed target is published through the
// network and marked posted, or failed (retried later, or the account is set to "reconnect").
// The demo company is never claimed.
export const config = { maxDuration: 300 };
// One at a time: nothing is claimed until we are ready to send it, so running out of time never leaves a post
// half claimed, and each one gets the newest sign-in. New work starts within these times; the slowest single
// post (a video) takes under 2 minutes more.
const POSTS_UNTIL_MS = 80000;
const FOLLOWUPS_UNTIL_MS = 120000;

type Done = { target?: string; send?: string; status: string };
const asNetError = (err: unknown) => (err instanceof NetError ? err : new NetError('Something went wrong while posting. We’ll try again.', { retry: true }));

// It is out on the network, so a problem while writing that down must never lead to posting it again
async function record(save: () => Promise<unknown>) {
  try { await save(); } catch { await save(); }
}
const NOT_RECORDED = new NetError('This went out, but we couldn’t save that. Check the network before trying again.');

async function sendPost(srv: Srv, item: any): Promise<Done> {
  try {
    const conn = await freshConn(srv, item);
    const out = await publish(conn, { body: item.body, link_url: item.link_url, image_url: item.image_url, title: item.title }, item.target);
    await record(() => srv('social_srv_published', { p_target: item.target, p_external_id: out.external_id, p_url: out.url })).catch(() => { throw NOT_RECORDED; });
    return { target: item.target, status: 'published' };
  } catch (err) {
    const net = asNetError(err);
    await srv('social_srv_failed', { p_target: item.target, p_error: net.message, p_retry: net.retry, p_reconnect: net.reconnect }).catch(() => undefined);
    return { target: item.target, status: 'failed' };
  }
}

async function sendFollowUp(srv: Srv, item: any): Promise<Done> {
  try {
    const conn = await freshConn(srv, item);
    const id = await followUp(conn, { root_id: item.root_id, parent_id: item.parent_id }, item.body, item.send);
    await record(() => srv('social_srv_followup_done', { p_send: item.send, p_ok: true, p_external_id: id, p_error: null })).catch(() => { throw NOT_RECORDED; });
    return { send: item.send, status: 'sent' };
  } catch (err) {
    const net = asNetError(err);
    await srv('social_srv_followup_done', { p_send: item.send, p_ok: false, p_external_id: null, p_error: net.message, p_retry: net.retry, p_reconnect: net.reconnect }).catch(() => undefined);
    return { send: item.send, status: 'failed' };
  }
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  if (!fromScheduler(req)) return res.status(403).json({ error: 'Not allowed' });
  const srv = srvClient();
  if (!srv) return res.status(503).json({ error: 'Publishing isn’t switched on for this server yet' });

  const started = Date.now();
  const done: Done[] = [];
  const sendAll = async (claim: string, args: Record<string, unknown>, send: (srv: Srv, item: any) => Promise<Done>, until: number) => {
    while (Date.now() - started < until) {
      const [item] = (await srv<any[]>(claim, { p_limit: 1, ...args })) || [];
      if (!item) return;
      done.push(await send(srv, item));
    }
  };
  try {
    await sendAll('social_srv_due', { p_networks: ALL_NETWORKS }, sendPost, POSTS_UNTIL_MS);
    await sendAll('social_srv_followups_due', {}, sendFollowUp, FOLLOWUPS_UNTIL_MS);
    return res.status(200).json({ done });
  } catch (err: any) {
    console.error('Social publishing failed:', err?.message || err);
    return res.status(500).json({ error: 'Something went wrong. Please try again.' });
  }
}
