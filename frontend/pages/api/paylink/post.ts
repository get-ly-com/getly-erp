import type { NextApiRequest, NextApiResponse } from 'next';

// Some gateways only open their payment page from a form POST (Transbank Webpay Plus posts token_ws).
// This answers a small page that posts the form straight away. Only the listed gateway hosts are allowed,
// and only the one token field is passed, so it cannot be used to post anything else anywhere else.
const ALLOWED: Record<string, string> = {
  'webpay3g.transbank.cl': 'token_ws',
  'webpay3gint.transbank.cl': 'token_ws'
};
const esc = (v: string) => v.replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

export default function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  let url: URL;
  try { url = new URL(String(req.query.u || '')); } catch { return res.status(400).send('Unknown payment page'); }
  const field = ALLOWED[url.hostname];
  const value = String(req.query[field || ''] || '');
  if (url.protocol !== 'https:' || !field || !/^[A-Za-z0-9_-]{10,200}$/.test(value)) return res.status(400).send('Unknown payment page');
  res.setHeader('Content-Type', 'text/html; charset=utf-8');
  res.status(200).send(`<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Opening the payment page</title></head>
<body style="font-family:system-ui,sans-serif;padding:24px"><form id="f" method="POST" action="${esc(url.href)}"><input type="hidden" name="${field}" value="${esc(value)}">
<p>Opening the secure payment page…</p><button type="submit">Continue to payment</button></form><script>document.getElementById('f').submit();</script></body></html>`);
}
