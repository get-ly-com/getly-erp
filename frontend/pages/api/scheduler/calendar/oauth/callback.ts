import type { NextApiRequest, NextApiResponse } from 'next';
import { realFetch, runSync, serverDb } from '@/lib/calendarRunner';
import { CalProvider, REDIRECT_PATH, SyncError, exchangeCode } from '@/lib/calendarSync';
import { RouteError, appOrigin, limitShared, sendError, signedIn, subOf } from '@/lib/serverDb';
import { serviceKey } from '@/lib/serverKeys';

// POST /api/scheduler/calendar/oauth/callback { tenant, provider, state, code }
// Called by /dashboard/scheduler/calendars when Google or Microsoft sends the person back. Checks the state
// (same person, 15 minutes), swaps the code for tokens with the company's app secret, stores the tokens in Vault
// (scheduler.cal_srv_oauth_complete) and runs a first sync of that calendar.
export const config = { maxDuration: 30 };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    const key = serviceKey('automations');
    if (!key) throw new RouteError('Calendar sync isn’t switched on for this server yet', 503);
    await limitShared(`calcb:${subOf(token) || token.slice(-16)}`, 10, 60);
    const provider = String(req.body?.provider || '') as CalProvider;
    const state = String(req.body?.state || '');
    const code = String(req.body?.code || '');
    if (provider !== 'google' && provider !== 'microsoft') throw new RouteError('Unknown calendar');
    if (!state || !code || code.length > 2000) throw new RouteError('The sign-in didn’t finish. Start connecting again.');
    const scheduler = db.schema('scheduler');
    const app = await scheduler.rpc('cal_srv_oauth_app', { p_key: key, p_tenant: tenant, p_provider: provider, p_state: state });
    if (app.error) throw new RouteError(app.error.message, 400);

    let found;
    try {
      found = await exchangeCode(provider, app.data, code, `${appOrigin(req)}${REDIRECT_PATH}`, realFetch);
    } catch (err) {
      if (err instanceof SyncError) throw new RouteError(err.message, 400);
      throw err;
    }
    const done = await scheduler.rpc('cal_srv_oauth_complete', { p_key: key, p_tenant: tenant, p_provider: provider, p_state: state, p_email: found.email, p_tokens: found.tokens });
    if (done.error) throw new RouteError(done.error.message, 400);

    // First sync straight away; if it fails the cron tries again and the screen shows the error
    await runSync(serverDb(), key, { connection: done.data.id, deadline: Date.now() + 15000 }).catch(() => null);
    res.json({ ok: true, connection: done.data });
  } catch (err) {
    sendError(res, err);
  }
}
