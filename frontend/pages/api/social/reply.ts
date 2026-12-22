import type { NextApiRequest, NextApiResponse } from 'next';
import { NetError } from '@/lib/socialNetworks';
import { reply } from '@/lib/socialDispatch';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';
import { freshConn, srvClient } from '@/lib/socialServer';

// POST /api/social/reply { tenant, item, text, done } -> { ok }
// Answers a synced comment through the network. social.reply_begin checks the person may reply
// (editor, not the demo, account connected) and makes a one-time job; only the server, with the
// server key, can read the account's token for that job.
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { tenant, db, token } = signedIn(req);
    limit(`social-reply:${subOf(token)}`, 20);
    const srv = srvClient();
    if (!srv) throw new RouteError('Replying from ErpJoy isn’t switched on for this server yet', 503);
    const begun = await db.schema('social').rpc('reply_begin', {
      p_tenant: tenant, p_item: String(req.body?.item || ''), p_text: String(req.body?.text || ''), p_done: req.body?.done !== false
    });
    if (begun.error) throw new RouteError(begun.error.message, 400);
    const job = await srv<any>('social_srv_reply_job', { p_job: begun.data });
    try {
      const conn = await freshConn(srv, job);
      const id = await reply(conn, { comment_id: job.comment_id, parent_id: job.parent_id }, job.body);
      await srv('social_srv_reply_done', { p_job: job.job, p_ok: true, p_external_id: id, p_error: null });
      res.json({ ok: true });
    } catch (err: any) {
      const message = err instanceof NetError ? err.message : 'The reply didn’t go through. Please try again.';
      await srv('social_srv_reply_done', { p_job: job.job, p_ok: false, p_external_id: null, p_error: message }).catch(() => undefined);
      throw new RouteError(message, 400);
    }
  } catch (err) {
    sendError(res, err);
  }
}
