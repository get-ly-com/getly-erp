// Server only: fetch for addresses a company typed in (a Mastodon server, a feed, a video link).
// Each host is looked up once, checked to be public, and connected to by that address, so a name can't
// point at our own network. Every redirect is checked the same way, and answers have a size limit.
import https from 'https';
import { publicHost } from './publicAddress';

const TIMEOUT_MS = 20000;
const MB = 1024 * 1024;

export class TooBig extends Error {}

type Options = { maxBytes?: number; redirects?: number };

async function once(url: URL, init: RequestInit, maxBytes: number): Promise<Response> {
  if (url.protocol !== 'https:' || url.username || url.password || (url.port && url.port !== '443')) throw new Error('Only plain https addresses can be read');
  const to = await publicHost(url.hostname);
  // Request works out the body and its content type for text, forms and files alike
  const made = new Request(url, { method: init.method || 'GET', headers: init.headers, body: init.body });
  const body = made.body ? Buffer.from(await made.arrayBuffer()) : null;
  const headers: Record<string, string> = { 'User-Agent': 'ErpJoy (+https://erpjoy.com)', ...Object.fromEntries(made.headers) };
  if (body) headers['content-length'] = String(body.length);
  const lookup = (_host: string, opts: any, cb: any) => (opts?.all ? cb(null, [to]) : cb(null, to.address, to.family));
  return new Promise<Response>((resolve, reject) => {
    const req = https.request(url, { method: made.method, headers, lookup, signal: AbortSignal.timeout(TIMEOUT_MS) }, async (res) => {
      try {
        const parts: Buffer[] = [];
        let size = 0;
        for await (const part of res) {
          size += part.length;
          if (size > maxBytes) { res.destroy(); throw new TooBig('That file is too big'); }
          parts.push(part);
        }
        const status = res.statusCode || 502;
        const out = new Headers();
        Object.entries(res.headers).forEach(([k, v]) => { if (v !== undefined && k !== 'set-cookie') out.set(k, Array.isArray(v) ? v.join(', ') : v); });
        resolve(new Response([204, 205, 304].includes(status) ? null : new Uint8Array(Buffer.concat(parts)), { status, headers: out }));
      } catch (err) { reject(err); }
    });
    req.on('error', reject);
    req.end(body || undefined);
  });
}

// `redirects` only applies to reading. A post is never sent on to another address.
export function publicFetch({ maxBytes = 2 * MB, redirects = 0 }: Options = {}): typeof fetch {
  return async (input, init: RequestInit = {}) => {
    let url = new URL(String(input));
    for (let left = redirects; ; left--) {
      const res = await once(url, init, maxBytes);
      const next = res.headers.get('location');
      if (res.status < 300 || res.status >= 400 || !next || left <= 0 || (init.method || 'GET') !== 'GET') return res;
      const target = new URL(next, url);
      // A key meant for one site is never handed to another
      if (target.host !== url.host && new Headers(init.headers).has('authorization')) return res;
      url = target;
    }
  };
}
