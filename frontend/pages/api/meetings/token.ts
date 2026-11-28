import type { NextApiRequest, NextApiResponse } from 'next';
import { randomBytes } from 'crypto';
import { AccessToken, TrackSource } from 'livekit-server-sdk';
import { RouteError, limit, overLimit, sendError, signedIn, subOf, userClient } from '@/lib/serverDb';

// Getly Meetings call tokens (LiveKit).
//   GET  /api/meetings/token                      -> { livekit: true | false }  (is the call room switched on?)
//   POST /api/meetings/token { tenant, meeting, name? } -> member token, signed in with a Bearer token
//   POST /api/meetings/token { code, name }       -> guest token, from a meeting's guest link
// The database decides who may join (scheduler.meeting_room for members, public.meeting_guest_room for
// guests); this route only signs a short-lived token for the room it is told. The LiveKit key and secret
// never leave the server; only LIVEKIT_URL goes back to the browser. Without them the route answers
// 503 { livekit: false } and Meetings keeps using its Jitsi links.

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const CODE = /^[A-Za-z0-9_-]{24}$/;
const TTL_SECONDS = 2 * 60 * 60;

const liveKit = () => {
  const url = (process.env.LIVEKIT_URL || '').trim();
  const key = (process.env.LIVEKIT_API_KEY || '').trim();
  const secret = (process.env.LIVEKIT_API_SECRET || '').trim();
  if (!url || !key || !secret || !/^(wss|https):\/\//.test(url)) return null;
  return { url, key, secret };
};

// A name a guest typed: printable, trimmed, at most 60 characters
const cleanName = (value: unknown) => String(value || '').replace(/[\u0000-\u001f\u007f<>]/g, '').replace(/\s+/g, ' ').trim().slice(0, 60);

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  const lk = liveKit();
  if (req.method === 'GET') return res.status(200).json({ livekit: !!lk });
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  if (!lk) return res.status(503).json({ livekit: false, error: 'Getly Meetings rooms aren’t switched on yet' });

  try {
    const body = req.body || {};

    if (typeof body.code === 'string') {
      // Guest: the code is the only thing the database is asked about
      if (await overLimit(req, res, 'meeting-guest', 20, 60)) return;
      const name = cleanName(body.name);
      if (name.length < 1) throw new RouteError('Type your name so people know who joined');
      if (!CODE.test(body.code)) throw new RouteError('This meeting link isn’t active. Ask the person who invited you for a new one.', 404);
      const { data, error } = await userClient('').rpc('meeting_guest_room', { p_code: body.code });
      if (error || !data?.room) throw new RouteError('This meeting link isn’t active. Ask the person who invited you for a new one.', 404);
      const at = new AccessToken(lk.key, lk.secret, {
        identity: `guest-${randomBytes(9).toString('hex')}`,
        name: `${name} (guest)`,
        ttl: TTL_SECONDS,
        metadata: JSON.stringify({ guest: true })
      });
      at.addGrant({
        roomJoin: true, room: String(data.room), canSubscribe: true, canPublish: true, canPublishData: true,
        canPublishSources: [TrackSource.CAMERA, TrackSource.MICROPHONE, TrackSource.SCREEN_SHARE, TrackSource.SCREEN_SHARE_AUDIO],
        canUpdateOwnMetadata: false, roomAdmin: false
      });
      return res.status(200).json({ livekit: true, url: lk.url, token: await at.toJwt(), name: `${name} (guest)` });
    }

    // Member: the database checks the person belongs to the meeting's company
    const { token, tenant, db } = signedIn(req);
    limit(`meeting-token:${subOf(token) || token.slice(-16)}`, 20);
    const meeting = String(body.meeting || '');
    if (!UUID.test(meeting)) throw new RouteError('Not found', 404);
    const { data, error } = await db.schema('scheduler').rpc('meeting_room', { p_tenant: tenant, p_meeting: meeting });
    if (error) {
      const status = /not found/i.test(error.message || '') || error.code === '42501' ? 404 : 400;
      throw new RouteError(status === 404 ? 'Not found' : error.message, status);
    }
    if (!data?.room || !data?.identity) throw new RouteError('Not found', 404);
    const at = new AccessToken(lk.key, lk.secret, {
      identity: String(data.identity),
      // A member may change how their name shows in the call; their identity stays their user id
      name: cleanName(body.name) || String(data.name || 'Team member'),
      ttl: TTL_SECONDS,
      metadata: JSON.stringify({ guest: false, host: !!data.is_host })
    });
    at.addGrant({
      roomJoin: true, room: String(data.room), canSubscribe: true, canPublish: true, canPublishData: true,
      canUpdateOwnMetadata: false, roomAdmin: !!data.can_manage
    });
    return res.status(200).json({ livekit: true, url: lk.url, token: await at.toJwt(), room: data });
  } catch (err) {
    sendError(res, err);
  }
}
