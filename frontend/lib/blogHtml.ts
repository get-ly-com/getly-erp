import type { IncomingMessage } from 'http';

// Blog helpers that run on the server as well as in the browser (no DOM needed).
// The post body is written with the knowledge base editor and cleaned before it is saved; the public
// pages clean it once more here before they render it, so a post can never run code on a reader's screen.

const KEEP = new Set(['p', 'br', 'b', 'strong', 'i', 'em', 'u', 's', 'h2', 'h3', 'h4', 'ul', 'ol', 'li', 'blockquote', 'a', 'code', 'pre',
  'hr', 'table', 'thead', 'tbody', 'tr', 'th', 'td']);
const DROP_WITH_TEXT = /<(script|style|iframe|object|embed|form|template|svg|math|noscript|textarea|select|title|head)\b[^>]*>[\s\S]*?<\/\1\s*>/gi;
const SAFE_HREF = /^(https?:|mailto:|\/(?!\/)|#)/i;

const escText = (text: string) => text.replace(/&(?!(#\d+|#x[0-9a-f]+|[a-z][a-z0-9]{1,31});)/gi, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const escAttr = (text: string) => text.replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const decode = (text: string) => text.replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&');

export function safeHtml(html: string): string {
  if (!html) return '';
  const source = html.replace(/<!--[\s\S]*?-->/g, '').replace(DROP_WITH_TEXT, '');
  const tag = /<(\/?)([a-zA-Z][a-zA-Z0-9]*)\b([^>]*)>/g;
  let out = '';
  let last = 0;
  let match: RegExpExecArray | null;
  while ((match = tag.exec(source))) {
    out += escText(source.slice(last, match.index));
    last = tag.lastIndex;
    const closing = match[1] === '/';
    const name = match[2].toLowerCase();
    if (!KEEP.has(name)) continue;
    if (closing) { if (name !== 'br' && name !== 'hr') out += `</${name}>`; continue; }
    if (name === 'a') {
      const found = /\bhref\s*=\s*("([^"]*)"|'([^']*)'|([^\s>]+))/i.exec(match[3]);
      const href = decode((found?.[2] ?? found?.[3] ?? found?.[4] ?? '').trim());
      out += SAFE_HREF.test(href) ? `<a href="${escAttr(href)}" rel="noopener noreferrer nofollow"${/^https?:/i.test(href) ? ' target="_blank"' : ''}>` : '<a>';
      continue;
    }
    out += `<${name}>`;
  }
  out += escText(source.slice(last));
  return out;
}

export const plainText = (html: string) => decode((html || '').replace(/<[^>]*>/g, ' ').replace(/&nbsp;/g, ' ')).replace(/\s+/g, ' ').trim();

export const readMinutes = (html: string) => Math.max(1, Math.round(plainText(html).split(' ').filter(Boolean).length / 220));

export const xml = (text: string) => (text || '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&apos;');

// The site the reader came in on, so links in feeds and tags point at the same host
export function siteOrigin(req: IncomingMessage): string {
  const host = String(req.headers['x-forwarded-host'] || req.headers.host || '').split(',')[0].trim();
  const proto = String(req.headers['x-forwarded-proto'] || (host.startsWith('localhost') ? 'http' : 'https')).split(',')[0].trim();
  if (!/^[a-z0-9.-]+(:\d+)?$/i.test(host)) return 'https://api.get-ly.com';
  return `${proto === 'http' ? 'http' : 'https'}://${host}`;
}

export const BLOG_SLUG = /^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$/;
export const POST_SLUG = /^[a-z0-9]([a-z0-9-]{0,118}[a-z0-9])?$/;

export const longDate = (value?: string | null) =>
  value ? new Date(value).toLocaleDateString('en-GB', { day: 'numeric', month: 'long', year: 'numeric', timeZone: 'UTC' }) : '';

export type BlogHead = { slug: string; company: string; title: string; intro: string | null; logo_url: string | null; brand_color: string | null };
export type BlogCard = {
  slug: string; title: string; excerpt: string | null; cover_url: string | null; cover_alt: string | null; author: string | null;
  category: string | null; tags: string[]; published_at: string; updated_at: string;
};
