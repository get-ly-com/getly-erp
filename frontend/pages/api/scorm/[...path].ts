import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, userClient } from '@/lib/serverDb';
import { SCORM_BUCKET, contentType } from '@/lib/scorm';
import { injectShim } from '@/lib/scormShim';
import { openTicket, serviceClient, stillMember } from '@/lib/scormTicket';
import { safePath } from '@/lib/unzip';

// GET /api/scorm/k/<ticket>/<company>/<course>/<file...>
// Serves a SCORM package's files from the private scorm bucket.
//
// A package is HTML and script somebody uploaded, so every answer is sandboxed
// (Content-Security-Policy: sandbox without allow-same-origin): the course runs in an origin of its
// own and can't read this site's storage, cookies or sign-in, nor script the page that frames it.
// That also means its requests can't carry a cookie or sign-in header, so the launch page gets a
// sealed ticket for this one course from /api/scorm/ticket and puts it in the path. While the
// person's sign-in lasts the file is read as them (the storage policy decides); after that, for a
// course left open a long time, the server's own key reads it once it has checked the person is still
// a member of the company. HTML pages get the SCORM API script added (lib/scormShim).

export const config = { api: { responseLimit: false } };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// The course may run scripts, forms, pop-ups and dialogs, but never as this site
const SANDBOX_CSP = 'sandbox allow-scripts allow-forms allow-popups allow-modals';

// Asked for by this site itself (the launch page framing the course), or by a browser that doesn't say.
// Requests made from inside the sandboxed course arrive as "cross-site".
const fromApp = (req: NextApiRequest) => {
  const site = String(req.headers['sec-fetch-site'] || '');
  return site === '' || site === 'same-origin' || site === 'none';
};

// On every answer, errors too: nothing under this path is ever read as a page of this site.
// The page the launch page frames may only be framed by this site. A frame inside the course can't
// keep that rule: its parent is the sandboxed course page, whose origin is opaque and never counts as
// 'self' (checked in Chrome: both frame-ancestors 'self' and X-Frame-Options block it), so pages
// asked for from inside the sandbox go without it. They are still sandboxed and still need the ticket.
const guard = (req: NextApiRequest, res: NextApiResponse) => {
  const own = fromApp(req);
  res.setHeader('Content-Security-Policy', own ? `${SANDBOX_CSP}; frame-ancestors 'self'` : SANDBOX_CSP);
  if (own) res.setHeader('X-Frame-Options', 'SAMEORIGIN');
  res.setHeader('Vary', 'Sec-Fetch-Site');
  res.setHeader('X-Content-Type-Options', 'nosniff');
  // The sandboxed course is a different origin from this site, so its own scripts, fonts and
  // fetches of its own files are cross-origin reads. The ticket in the path is what guards them.
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');
};

const fail = (req: NextApiRequest, res: NextApiResponse, status: number, text: string) => {
  guard(req, res);
  res.setHeader('Content-Type', 'text/plain; charset=utf-8');
  res.setHeader('Cache-Control', 'no-store');
  res.status(status).send(text);
};

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method === 'OPTIONS') {
    guard(req, res);
    res.setHeader('Access-Control-Allow-Methods', 'GET, HEAD');
    res.setHeader('Access-Control-Allow-Headers', String(req.headers['access-control-request-headers'] || '*'));
    res.setHeader('Access-Control-Max-Age', '600');
    return res.status(204).end();
  }
  if (req.method !== 'GET' && req.method !== 'HEAD') return fail(req, res, 405, 'Use GET');
  const parts = ([] as string[]).concat(req.query.path || []);
  if (parts[0] !== 'k') return fail(req, res, 401, 'Open the course from Get-ly to sign in');
  const [, sealed, tenant, course, ...rest] = parts;
  const file = safePath(rest.join('/'));
  if (!sealed || !tenant || !course || !UUID.test(tenant) || !UUID.test(course) || !file) return fail(req, res, 404, 'Not found');

  try {
    const ticket = openTicket(sealed);
    if (!ticket) return fail(req, res, 401, 'Your sign-in ran out. Reopen the course.');
    // A ticket opens the one course it was made for
    if (ticket.t !== tenant.toLowerCase() || ticket.c !== course.toLowerCase()) return fail(req, res, 404, 'Not found');

    const name = `${tenant}/${course}/${file}`;
    let data: Blob | null = null;
    let expired = !ticket.j || ticket.x <= Date.now() / 1000 + 5;
    if (!expired) {
      const got = await userClient(ticket.j).storage.from(SCORM_BUCKET).download(name);
      if (got.error || !got.data) {
        if (!/jwt|token|expired/i.test(got.error?.message || '')) return fail(req, res, 404, 'Not found');
        expired = true;
      } else data = got.data;
    }
    if (expired) {
      const service = serviceClient();
      if (!service || !(await stillMember(service, ticket.t, ticket.u))) return fail(req, res, 401, 'Your sign-in ran out. Use Restart the player to carry on.');
      const got = await service.storage.from(SCORM_BUCKET).download(name);
      if (got.error || !got.data) return fail(req, res, 404, 'Not found');
      data = got.data;
    }
    if (!data) return fail(req, res, 404, 'Not found');

    const type = contentType(file);
    let body: Buffer = Buffer.from(await data.arrayBuffer());
    if (type.startsWith('text/html')) body = injectShim(body);
    else if (type === 'application/xhtml+xml') body = injectShim(body, true);

    guard(req, res);
    res.setHeader('Content-Type', type);
    res.setHeader('Content-Length', String(body.length));
    res.setHeader('Cache-Control', 'private, max-age=300');
    if (req.method === 'HEAD') return res.status(200).end();
    res.status(200).send(body);
  } catch (err) {
    if (err instanceof RouteError) return fail(req, res, err.status, err.message);
    fail(req, res, 502, 'The course file couldn’t be loaded. Try again.');
  }
}
