import type { NextApiRequest, NextApiResponse } from 'next';
import { CalProvider, REDIRECT_PATH, authorizeUrl } from '@/lib/calendarSync';
import { RouteError, appOrigin, sendError, signedIn } from '@/lib/serverDb';

// POST /api/scheduler/calendar/oauth/start { tenant, provider: 'google' | 'microsoft' } -> { url }
// The database makes a one-time state for the signed-in staff member (scheduler.cal_oauth_begin). The browser signs
// in with Google or Microsoft and comes back to /dashboard/scheduler/calendars?code=..&state=provider.state, which
// posts to /api/scheduler/calendar/oauth/callback.
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { tenant, db } = signedIn(req);
    const provider = String(req.body?.provider || '') as CalProvider;
    if (provider !== 'google' && provider !== 'microsoft') throw new RouteError('Choose Google or Outlook');
    const { data, error } = await db.schema('scheduler').rpc('cal_oauth_begin', { p_tenant: tenant, p_provider: provider });
    if (error) throw new RouteError(error.message, error.code === '42501' ? 403 : 400);
    res.json({ url: authorizeUrl(provider, data.client_id, `${appOrigin(req)}${REDIRECT_PATH}`, `${provider}.${data.state}`) });
  } catch (err) {
    sendError(res, err);
  }
}
