import type { NextApiRequest, NextApiResponse } from 'next';
import { realFetch, runSync, serverDb } from '@/lib/calendarRunner';
import { zoomAccessToken } from '@/lib/calendarSync';
import { RouteError, limitShared, sendError, signedIn, subOf } from '@/lib/serverDb';
import { serviceKey } from '@/lib/serverKeys';

// POST /api/scheduler/video
//   { tenant, action: 'link', booking }  staff: make (or retry) the video link and calendar event for one booking now
//                                        -> { ok, error }   (reload the booking to see the link)
//   { tenant, action: 'test_zoom' }      owners/admins: checks the company's Zoom Server-to-Server app gets a token
// The link is saved on the booking (scheduler.booking_srv_set_external), so the booking page, the manage-booking
// page, the dashboard and the reminder email all show it.
export const config = { maxDuration: 30 };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    const key = serviceKey('automations');
    if (!key) throw new RouteError('Video links aren’t switched on for this server yet', 503);
    await limitShared(`schedvideo:${subOf(token) || token.slice(-16)}`, 10, 60);
    const scheduler = db.schema('scheduler');
    const action = String(req.body?.action || 'link');

    if (action === 'test_zoom') {
      const settings = await scheduler.rpc('video_settings_get', { p_tenant: tenant });
      if (settings.error) throw new RouteError(settings.error.message, 400);
      if (!settings.data?.can_manage) throw new RouteError('Only owners and admins can do that', 403);
      const app = await serverDb().rpc('cal_srv_zoom_app', { p_key: key, p_tenant: tenant });
      if (app.error) throw new RouteError(app.error.message, 400);
      if (!app.data) throw new RouteError('Add the Zoom app first');
      try { await zoomAccessToken(app.data, realFetch); } catch (err: any) { throw new RouteError(err.message, 400); }
      return res.json({ ok: true });
    }

    if (action === 'link') {
      const asked = await scheduler.rpc('booking_video_request', { p_tenant: tenant, p_booking: String(req.body?.booking || '') });
      if (asked.error) throw new RouteError(asked.error.message, asked.error.code === '42501' ? 403 : 400);
      const report = await runSync(serverDb(), key, { booking: asked.data as string, deadline: Date.now() + 20000 });
      return res.json({ ok: report.booking_errors === 0, error: report.errors[0] || null });
    }
    throw new RouteError('Unknown action');
  } catch (err) {
    sendError(res, err);
  }
}
