import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, limit, sendError, tokenOf, userClient } from '@/lib/serverDb';
import { SCORM_BUCKET } from '@/lib/scorm';
import { TICKET_HOURS, sealTicket } from '@/lib/scormTicket';
import { sameOrigin } from '@/lib/serverRpc';

// POST /api/scorm/ticket  { tenant, course }  (Authorization: Bearer <access token>)
// A course runs in a sandboxed frame with no access to this site's sign-in, cookies or storage, so its
// file requests can't carry the sign-in. The launch page calls this first. The sign-in is checked,
// the person must be able to read that course's files (the storage policy: members of the company),
// and the answer is a sealed ticket for that one course that goes in the path of the frame's address.

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    if (!sameOrigin(req)) throw new RouteError('Open the course from Get-ly', 403);
    const token = tokenOf(req);
    if (!token) throw new RouteError('Sign in first', 401);
    const tenant = String(req.body?.tenant || '');
    const course = String(req.body?.course || '');
    if (!UUID.test(tenant) || !UUID.test(course)) throw new RouteError('Course not found', 404);

    const db = userClient(token);
    // The sign-in service checks the token itself; the id it answers with is the one the ticket carries
    const { data: who, error: whoError } = await db.auth.getUser(token);
    const user = who?.user?.id || '';
    if (whoError || !user) throw new RouteError('Sign in again', 401);
    limit(`scorm-ticket:${user}`, 30);

    // Read as the person: the storage policy only shows the course's files to members of the company
    const { data: files, error: listError } = await db.storage.from(SCORM_BUCKET).list(`${tenant}/${course}`, { limit: 1 });
    if (listError || !files || !files.length) throw new RouteError('Course not found', 404);

    let exp = 0;
    try { exp = Number(JSON.parse(Buffer.from(token.split('.')[1], 'base64url').toString()).exp) || 0; } catch { exp = 0; }
    const now = Math.floor(Date.now() / 1000);
    if (exp <= now) throw new RouteError('Sign in again', 401);

    const ends = now + TICKET_HOURS * 3600;
    const ticket = sealTicket({ t: tenant.toLowerCase(), c: course.toLowerCase(), u: user, e: ends, j: token, x: exp });
    res.setHeader('Cache-Control', 'no-store');
    res.status(200).json({ ticket, expires_in: ends - now });
  } catch (err) {
    sendError(res, err);
  }
}
