// Server only. Helpers for the Discovery routes: database calls in the discovery schema as the
// signed-in person, and a fetch that only reaches public https hosts.
import { lookup } from 'dns/promises';
import { isIP } from 'net';
import type { SupabaseClient } from '@supabase/supabase-js';
import { RouteError } from './serverDb';

export async function dcall<T = any>(db: SupabaseClient, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('discovery').rpc(name, args);
  if (error) {
    const status = error.code === 'P0001' ? (/not found$/i.test(error.message) ? 404 : 400) : error.code === '42501' ? 403 : 400;
    throw new RouteError(error.message || 'That didn’t work', status);
  }
  return data as T;
}

const privateV4 = (ip: string) => {
  const [a, b] = ip.split('.').map(Number);
  return a === 10 || a === 127 || a === 0 || (a === 169 && b === 254) || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) || (a === 100 && b >= 64 && b <= 127) || a >= 224;
};
const privateV6 = (ip: string) => {
  const x = ip.toLowerCase();
  return x === '::1' || x === '::' || x.startsWith('fc') || x.startsWith('fd') || x.startsWith('fe80') || x.startsWith('::ffff:');
};

async function assertPublic(url: URL) {
  if (url.protocol !== 'https:') throw new RouteError('Only https addresses can be read');
  const host = url.hostname.replace(/^\[|\]$/g, '');
  const addresses = isIP(host) ? [{ address: host, family: isIP(host) }] : await lookup(host, { all: true }).catch(() => []);
  if (!addresses.length) throw new RouteError(`Couldn’t find ${host}`);
  if (addresses.some((a) => (a.family === 4 ? privateV4(a.address) : privateV6(a.address)))) throw new RouteError('That address isn’t on the public internet');
}

const MAX_BYTES = 2_000_000;

// Follows up to three redirects, checking every hop
export async function fetchPublic(raw: string): Promise<{ text: string; type: string }> {
  let url = new URL(raw);
  for (let hop = 0; hop < 4; hop++) {
    await assertPublic(url);
    const response = await fetch(url, {
      redirect: 'manual',
      headers: { 'User-Agent': 'Get-ly Discovery (+https://get-ly.com)', Accept: 'application/rss+xml, application/atom+xml, application/json, text/xml, */*' },
      signal: AbortSignal.timeout(15000)
    });
    if (response.status >= 300 && response.status < 400 && response.headers.get('location')) {
      url = new URL(response.headers.get('location')!, url);
      continue;
    }
    if (!response.ok) throw new RouteError(`The feed answered ${response.status}`);
    const length = Number(response.headers.get('content-length') || 0);
    if (length > MAX_BYTES) throw new RouteError('The feed is too large to read');
    const text = await response.text();
    if (text.length > MAX_BYTES) throw new RouteError('The feed is too large to read');
    return { text, type: response.headers.get('content-type') || '' };
  }
  throw new RouteError('The feed redirected too many times');
}

export type Item = { external_id: string; company: string; website: string; signal: string; link: string };

// Feeds often escape their HTML, so entities are decoded before tags are stripped
const decode = (s: string) => s
  .replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, '$1')
  .replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;|&apos;/g, "'")
  .replace(/&#(\d+);/g, (_, n) => String.fromCharCode(Number(n)))
  .replace(/<[^>]+>/g, ' ')
  .replace(/&amp;/g, '&').replace(/&nbsp;/g, ' ')
  .replace(/\s+/g, ' ').replace(/\s*Discussion \| Link\s*$/, '').trim();

const tag = (block: string, name: string) => {
  const m = block.match(new RegExp(`<${name}(?:\\s[^>]*)?>([\\s\\S]*?)</${name}>`, 'i'));
  return m ? decode(m[1]) : '';
};

// "Show HN: Acme – invoices for plumbers" -> "Acme"
const companyFrom = (title: string) => title
  .replace(/^(show hn|launch hn|ask hn)\s*:\s*/i, '')
  .split(/\s[–—|-]\s|:\s/)[0]
  .trim()
  .slice(0, 200);

export function parseRss(xml: string, sourceName: string): Item[] {
  const blocks = xml.match(/<(item|entry)[\s>][\s\S]*?<\/\1>/gi) || [];
  return blocks.slice(0, 200).map((b) => {
    const title = tag(b, 'title');
    const hrefLink = b.match(/<link[^>]*href="([^"]+)"/i)?.[1] || '';
    const link = (tag(b, 'link') || hrefLink).trim();
    const id = tag(b, 'guid') || tag(b, 'id') || link || title;
    const summary = (tag(b, 'description') || tag(b, 'summary') || tag(b, 'content')).slice(0, 600);
    return { external_id: id.slice(0, 500), company: companyFrom(title), website: link, signal: `${sourceName}: ${title}${summary ? `. ${summary}` : ''}`.slice(0, 1000), link };
  }).filter((i) => i.company && i.external_id);
}

const at = (obj: any, path: string) => (path ? path.split('.').reduce((o, k) => (o == null ? o : o[k]), obj) : obj);

export function parseJson(text: string, itemsPath: string, fields: Record<string, string>, sourceName: string): Item[] {
  let data: any;
  try { data = JSON.parse(text); } catch { throw new RouteError('The address didn’t return JSON'); }
  const list = at(data, itemsPath);
  if (!Array.isArray(list)) throw new RouteError('No list was found at that items path');
  return list.slice(0, 200).map((x: any) => {
    const str = (key: string) => (fields[key] ? String(at(x, fields[key]) ?? '') : '').slice(0, 1000);
    const company = str('company');
    return { external_id: (str('id') || str('link') || company).slice(0, 500), company: company.slice(0, 200), website: str('website'), signal: `${sourceName}: ${str('signal')}`.slice(0, 1000), link: str('link') };
  }).filter((i) => i.company && i.external_id);
}
