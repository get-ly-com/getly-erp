import type { NextApiRequest, NextApiResponse } from 'next';
import { runSync, serverDb } from '@/lib/calendarRunner';
import { noStore } from '@/lib/serverRpc';
import { RouteError, limitShared, sendError, signedIn, subOf, tokenOf } from '@/lib/serverDb';
import { serviceKey, wakeKey } from '@/lib/serverKeys';
import { sameSecret } from '@/lib/waServer';

// POST /api/scheduler/calendar/sync
//   Cron: pg_cron runs scheduler.calendar_kick() every 5 minutes, which posts here with the X-Einvoice-Key header
//         (or Vercel cron with Authorization: Bearer CRON_SECRET). Syncs every due calendar and pending booking.
//   "Sync now": signed in, { tenant, connection } -> marks it due (own calendar, or any for owners/admins)
//         and syncs it at once.
// Pulls busy times (Google freeBusy / Microsoft calendarView) into scheduler.busy_blocks so free slots skip them,
// and pushes new, moved and cancelled bookings as events, with Meet / Teams / Zoom links (lib/calendarSync.ts).
// Every scheduler.cal_srv_* / booking_srv_* call needs the automations server key.
export const config = { maxDuration: 60 };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  try {
    const key = serviceKey('automations');
    if (!key) throw new RouteError('Calendar sync isn’t switched on for this server yet', 503);
    const given = String(req.headers['x-einvoice-key'] || '');
    const wake = wakeKey();
    const cron = (given && wake && sameSecret(given, wake))
      || (process.env.CRON_SECRET && sameSecret(String(req.headers.authorization || ''), `Bearer ${process.env.CRON_SECRET}`));

    if (cron) return res.status(200).json(await runSync(serverDb(), key));

    if (!tokenOf(req)) throw new RouteError('Not allowed', 403);
    const { token, tenant, db } = signedIn(req);
    await limitShared(`calsync:${subOf(token) || token.slice(-16)}`, 6, 60);
    const { data, error } = await db.schema('scheduler').rpc('calendar_sync_now', { p_tenant: tenant, p_id: String(req.body?.connection || '') });
    if (error) throw new RouteError(error.message, error.code === '42501' ? 403 : 400);
    const report = await runSync(serverDb(), key, { connection: data as string, deadline: Date.now() + 40000 });
    res.status(200).json({ ok: report.calendar_errors === 0 && report.booking_errors === 0, ...report, errors: report.errors.slice(0, 3) });
  } catch (err) {
    sendError(res, err);
  }
}
