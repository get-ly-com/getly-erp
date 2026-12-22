import { NextFetchEvent, NextRequest, NextResponse } from 'next/server';
import { shieldCheck } from '@/lib/shieldProxy';

// Routing by host:
//  * api.get-ly.com shows the developer portal at its root. Every /api/... path on that host still reaches the gateway.
//  * A company's own shop domain (commerce.shop_domains, migration 1505) serves its online shop at the root:
//    shop.brand.com/ -> /shop/<slug>, /p/<product> -> /shop/<slug>/p/<product>, /c/<collection> -> /shop/<slug>/c/<collection>.
//  * Trailing slashes: get-ly.com (a static site that adds them) passes /store/... on to this app, so shop paths with
//    a trailing slash are served as they are; everything else is redirected to the address without it, as before.
//  * Visitor blocking (migration 8800) is checked first: see lib/shieldProxy.ts.

const APP_HOSTS = /^(app\.erpjoy\.com|api\.erpjoy\.com|erpjoy\.com|www\.erpjoy\.com|app\.get-ly\.com|api\.get-ly\.com|get-ly\.com|www\.get-ly\.com|localhost|127\.0\.0\.1|[a-z0-9-]+\.vercel\.app)(:\d+)?$/i;
const SUPABASE_URL = process.env.NEXT_PUBLIC_SUPABASE_URL;
const SUPABASE_KEY = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;

// Host -> shop slug, kept for a minute per server instance so each page view is not a database call
const cache = new Map<string, { slug: string | null; at: number }>();
async function shopForHost(host: string): Promise<string | null> {
  const hit = cache.get(host);
  if (hit && Date.now() - hit.at < 60_000) return hit.slug;
  let slug: string | null = null;
  try {
    const res = await fetch(`${SUPABASE_URL}/rest/v1/rpc/shop_by_domain`, {
      method: 'POST',
      headers: { apikey: SUPABASE_KEY || '', Authorization: `Bearer ${SUPABASE_KEY}`, 'Content-Type': 'application/json', 'Content-Profile': 'commerce' },
      body: JSON.stringify({ p_host: host })
    });
    if (res.ok) {
      const value = await res.json();
      slug = typeof value === 'string' && /^[a-z0-9-]{3,40}$/.test(value) ? value : null;
    }
  } catch {
    return hit?.slug ?? null;
  }
  cache.set(host, { slug, at: Date.now() });
  return slug;
}

export async function proxy(req: NextRequest, event: NextFetchEvent) {
  const defer = (work: Promise<unknown>) => event.waitUntil(work);
  const host = (req.headers.get('x-forwarded-host') || req.headers.get('host') || '').toLowerCase().split(',')[0].trim();
  const { pathname } = req.nextUrl;

  if (!APP_HOSTS.test(host) && host) {
    if (pathname.startsWith('/_next') || pathname.startsWith('/api/') || pathname.startsWith('/shop/') || /\.[a-z0-9]{2,5}$/i.test(pathname)) {
      return (await shieldCheck(req, defer)) || NextResponse.next();
    }
    const slug = await shopForHost(host.replace(/:\d+$/, ''));
    const blocked = await shieldCheck(req, defer, slug);
    if (blocked) return blocked;
    const url = req.nextUrl.clone();
    if (!slug) {
      url.pathname = '/404';
      return NextResponse.rewrite(url, { status: 404 });
    }
    const rest = pathname === '/' ? '' : pathname.replace(/\/+$/, '');
    url.pathname = `/shop/${slug}${rest}`;
    return NextResponse.rewrite(url);
  }

  const blocked = await shieldCheck(req, defer);
  if (blocked) return blocked;

  if (pathname.length > 1 && pathname.endsWith('/')) {
    // Build a plain URL: a cloned nextUrl keeps the trailing slash when skipTrailingSlashRedirect is on
    const stripped = new URL(pathname.replace(/\/+$/, '') + req.nextUrl.search, req.url);
    if (/^\/(store|shop)\//.test(pathname)) {
      stripped.pathname = stripped.pathname.replace(/^\/store\//, '/shop/');
      return NextResponse.rewrite(stripped);
    }
    return NextResponse.redirect(stripped, 308);
  }

  if (host.startsWith('api.') && pathname === '/') {
    const url = req.nextUrl.clone();
    url.pathname = '/developers';
    return NextResponse.rewrite(url);
  }
  return NextResponse.next();
}

// Everything except Next's own files and static assets
export const config = { matcher: ['/((?!_next/static|_next/image|favicon.ico|sw.js|icons/).*)'] };
