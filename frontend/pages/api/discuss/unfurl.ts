import type { NextApiRequest, NextApiResponse } from 'next';
import { lookup } from 'dns/promises';
import { isIP } from 'net';
import { RouteError, limit, noGuests, sendError, subOf, tokenOf, userClient } from '@/lib/serverDb';

// GET /api/discuss/unfurl?url=... -> { title, description, image, site }
// Link previews for Team chat. Signed-in people only, a few a minute each.
// Only public web pages: anything that resolves to a private, loopback or link-local
// address is refused, redirects are checked the same way, and we read at most 400 KB.

const MAX_BYTES = 400_000;
const TIMEOUT_MS = 5000;
const MAX_REDIRECTS = 3;

const privateV4 = (ip: string) => {
  const [a, b] = ip.split('.').map(Number);
  return a === 10 || a === 127 || a === 0 || (a === 169 && b === 254) || (a === 172 && b >= 16 && b <= 31)
    || (a === 192 && b === 168) || (a === 100 && b >= 64 && b <= 127) || a >= 224;
};
const privateV6 = (ip: string) => {
  const v = ip.toLowerCase();
  if (v.startsWith('::ffff:')) return privateV4(v.slice(7));
  return v === '::1' || v === '::' || v.startsWith('fc') || v.startsWith('fd') || v.startsWith('fe8') || v.startsWith('fe9')
    || v.startsWith('fea') || v.startsWith('feb') || v.startsWith('ff');
};

async function checkHost(url: URL) {
  if (!['http:', 'https:'].includes(url.protocol)) throw new RouteError('Only web links can be previewed');
  if (url.username || url.password) throw new RouteError('That link can’t be previewed');
  if (url.port && !['80', '443'].includes(url.port)) throw new RouteError('That link can’t be previewed');
  const host = url.hostname.replace(/^\[|\]$/g, '');
  if (/^(localhost|.*\.local|.*\.internal)$/i.test(host)) throw new RouteError('That link can’t be previewed');
  const addresses = isIP(host) ? [{ address: host, family: isIP(host) }] : await lookup(host, { all: true });
  if (!addresses.length || addresses.some((a) => (a.family === 6 ? privateV6(a.address) : privateV4(a.address)))) {
    throw new RouteError('That link can’t be previewed');
  }
}

async function fetchPage(start: string) {
  let url = new URL(start);
  for (let hop = 0; hop <= MAX_REDIRECTS; hop += 1) {
    await checkHost(url);
    const response = await fetch(url, {
      redirect: 'manual',
      headers: { 'User-Agent': 'ErpJoyLinkPreview/1.0', Accept: 'text/html,application/xhtml+xml' },
      signal: AbortSignal.timeout(TIMEOUT_MS)
    });
    if (response.status >= 300 && response.status < 400 && response.headers.get('location')) {
      url = new URL(response.headers.get('location')!, url);
      continue;
    }
    if (!response.ok) throw new RouteError('That page didn’t answer', 404);
    if (!/text\/html|application\/xhtml/i.test(response.headers.get('content-type') || '')) throw new RouteError('No preview for this kind of link', 404);
    const reader = response.body?.getReader();
    if (!reader) throw new RouteError('That page was empty', 404);
    const chunks: Uint8Array[] = [];
    let size = 0;
    while (size < MAX_BYTES) {
      const { done, value } = await reader.read();
      if (done || !value) break;
      chunks.push(value);
      size += value.length;
    }
    reader.cancel().catch(() => undefined);
    return { html: Buffer.concat(chunks).toString('utf8'), url };
  }
  throw new RouteError('That link redirects too many times', 404);
}

const decode = (s: string) => s.replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"')
  .replace(/&#39;|&#x27;/g, "'").replace(/&#(\d+);/g, (_, n) => String.fromCharCode(Number(n))).replace(/\s+/g, ' ').trim();

function meta(html: string, names: string[]) {
  for (const name of names) {
    const tag = new RegExp(`<meta[^>]+(?:property|name)=["']${name}["'][^>]*>`, 'i').exec(html)?.[0];
    const content = tag && /content=["']([^"']*)["']/i.exec(tag)?.[1];
    if (content) return decode(content);
  }
  return '';
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    if (req.method !== 'GET') throw new RouteError('Use GET', 405);
    const token = tokenOf(req);
    noGuests(token);
    if (!token) throw new RouteError('Sign in first', 401);
    const { data, error } = await userClient(token).auth.getUser(token);
    if (error || !data?.user) throw new RouteError('Sign in first', 401);
    limit(`unfurl:${subOf(token)}`, 30);

    const raw = String(req.query.url || '').slice(0, 2000);
    let target: URL;
    try { target = new URL(raw); } catch { throw new RouteError('That isn’t a link'); }

    const { html, url } = await fetchPage(target.toString());
    const title = meta(html, ['og:title', 'twitter:title']) || decode(/<title[^>]*>([^<]{1,300})<\/title>/i.exec(html)?.[1] || '');
    const description = meta(html, ['og:description', 'twitter:description', 'description']).slice(0, 300);
    let image = meta(html, ['og:image', 'twitter:image']);
    try { image = image ? new URL(image, url).toString() : ''; } catch { image = ''; }
    if (image && !/^https:/i.test(image)) image = '';
    const site = meta(html, ['og:site_name']) || url.hostname.replace(/^www\./, '');
    if (!title && !description) throw new RouteError('No preview for this link', 404);

    res.setHeader('Cache-Control', 'private, max-age=3600');
    res.status(200).json({ title: title.slice(0, 200), description, image, site: site.slice(0, 80), url: url.toString() });
  } catch (err: any) {
    if (err?.name === 'TimeoutError' || err?.code === 'ENOTFOUND') return sendError(res, new RouteError('That page didn’t answer', 404));
    sendError(res, err);
  }
}
