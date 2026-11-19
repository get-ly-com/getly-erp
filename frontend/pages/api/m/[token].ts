import type { NextApiRequest, NextApiResponse } from 'next';
import { serverRpc } from '@/lib/serverRpc';

// Email tracking, by each email's own token:
//   GET  /api/m/<token>?l=2   a click on link 2: counted, then sent on to the real address
//   GET  /api/m/<token>?o=1   the open pixel
//   GET  /api/m/<token>?u=1   the unsubscribe link, which opens the confirm page
//   POST /api/m/<token>?u=1   one-click unsubscribe from the mail app (List-Unsubscribe-Post)

const TOKEN = /^[0-9a-f]{32}$/;
const PIXEL = Buffer.from('R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7', 'base64');

const page = (res: NextApiResponse, status: number, title: string, line: string) => {
  res.status(status).setHeader('Content-Type', 'text/html; charset=utf-8');
  res.send(`<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex"><title>${title}</title>`
    + '<style>body{margin:0;min-height:100vh;display:grid;place-items:center;padding:24px;background:#f7f7f9;color:#17171c;font:15px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,Arial,sans-serif}'
    + '.c{background:#fff;border:1px solid #e6e6eb;border-radius:16px;padding:28px;max-width:420px;text-align:center}h1{font-size:20px;margin:0 0 8px}p{color:#6b6b7a;margin:0}'
    + '@media (prefers-color-scheme:dark){body{background:#0f0f13;color:#ececf1}.c{background:#16161c;border-color:#272730}p{color:#9494a4}}</style></head>'
    + `<body><div class="c"><h1>${title}</h1><p>${line}</p></div></body></html>`);
};

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  const token = typeof req.query.token === 'string' ? req.query.token : '';
  res.setHeader('Cache-Control', 'no-store, max-age=0');
  res.setHeader('Referrer-Policy', 'no-referrer');

  if (req.query.o !== undefined) {
    if (TOKEN.test(token)) await serverRpc('track_open', { p_token: token });
    res.status(200).setHeader('Content-Type', 'image/gif');
    return res.send(PIXEL);
  }

  if (!TOKEN.test(token)) return page(res, 404, 'This link has expired', 'The email it came from may be old. You can close this page.');

  if (req.query.u !== undefined) {
    if (req.method === 'POST') {
      const done = await serverRpc('unsubscribe', { p_token: token });
      return done.ok ? res.status(200).send('Unsubscribed') : res.status(done.status).send(done.error);
    }
    res.redirect(302, `/lp/unsubscribe?t=${token}`);
    return;
  }

  if (req.method !== 'GET' && req.method !== 'HEAD') {
    res.setHeader('Allow', 'GET, HEAD, POST');
    return res.status(405).end();
  }

  const link = Number(req.query.l);
  if (!Number.isInteger(link) || link < 0) return page(res, 404, 'This link has expired', 'The email it came from may be old. You can close this page.');
  const result = await serverRpc<string | null>('track_click', { p_token: token, p_link: link });
  const url = result.ok ? result.data : null;
  // Only ever onward to a plain web address
  if (!url || !/^https?:\/\/[^\s]+$/i.test(url)) return page(res, 404, 'This link has expired', 'The email it came from may be old. You can close this page.');
  res.redirect(302, url);
}
