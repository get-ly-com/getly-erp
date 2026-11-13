import type { NextApiRequest, NextApiResponse } from 'next';
import { userClient } from '@/lib/serverDb';
import { SCORM_BUCKET, SCORM_COOKIE, contentType } from '@/lib/scorm';
import { safePath } from '@/lib/unzip';

// GET /api/scorm/<company>/<course>/<file...>
// Serves a SCORM package's files from this site, read from the private scorm bucket as the signed-in
// person (storage policies allow members of that company only). Same site means the course in the
// frame can find window.API on the launch page.

export const config = { api: { responseLimit: false } };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const fail = (res: NextApiResponse, status: number, text: string) => {
  res.setHeader('Content-Type', 'text/plain; charset=utf-8');
  res.setHeader('Cache-Control', 'no-store');
  res.status(status).send(text);
};

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET' && req.method !== 'HEAD') return fail(res, 405, 'Use GET');
  const parts = ([] as string[]).concat(req.query.path || []);
  const [tenant, course, ...rest] = parts;
  const file = safePath(rest.join('/'));
  if (!tenant || !course || !UUID.test(tenant) || !UUID.test(course) || !file) return fail(res, 404, 'Not found');

  const header = String(req.headers.authorization || '');
  const token = header.startsWith('Bearer ') ? header.slice(7).trim() : req.cookies?.[SCORM_COOKIE] || '';
  if (!token) return fail(res, 401, 'Open the course from Get-ly to sign in');

  try {
    const { data, error } = await userClient(token).storage.from(SCORM_BUCKET).download(`${tenant}/${course}/${file}`);
    if (error || !data) {
      const status = /jwt|token|expired/i.test(error?.message || '') ? 401 : 404;
      return fail(res, status, status === 401 ? 'Your sign-in ran out. Reopen the course.' : 'Not found');
    }
    const body = Buffer.from(await data.arrayBuffer());
    res.setHeader('Content-Type', contentType(file));
    res.setHeader('Content-Length', String(body.length));
    res.setHeader('Cache-Control', 'private, max-age=300');
    // Only the app itself may frame these pages
    res.setHeader('X-Frame-Options', 'SAMEORIGIN');
    res.setHeader('Content-Security-Policy', "frame-ancestors 'self'");
    res.setHeader('Cross-Origin-Resource-Policy', 'same-origin');
    if (req.method === 'HEAD') return res.status(200).end();
    res.status(200).send(body);
  } catch {
    fail(res, 502, 'The course file couldn’t be loaded. Try again.');
  }
}
