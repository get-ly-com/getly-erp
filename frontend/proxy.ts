import { NextFetchEvent, NextRequest, NextResponse } from 'next/server';
import { APP_HOSTS } from '@/lib/appHosts';
import { shieldCheck } from '@/lib/shieldProxy';

// Routing by host:
//  * api.erpjoy.com shows the developer portal at its root. Every /api/... path on that host still reaches the gateway.
//  * A company's own shop domain (commerce.shop_domains, migration 1505) serves its online shop at the root:
//    shop.brand.com/ -> /shop/<slug>, /p/<product> -> /shop/<slug>/p/<product>, /c/<collection> -> /shop/<slug>/c/<collection>.
//  * A company's own address for the app (core.app_domains, migration 9060) works exactly like app.erpjoy.com.
//  * Trailing slashes: erpjoy.com (a static site that adds them) passes /store/... on to this app, so shop paths with
//    a trailing slash are served as they are; everything else is redirected to the address without it, as before.
//  * Visitor blocking (migration 8800) is checked first: see lib/shieldProxy.ts.

const SUPABASE_URL = process.env.NEXT_PUBLIC_SUPABASE_URL;
const SUPABASE_KEY = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;

// What a host opens: the app itself, a shop, or nothing. Kept for a minute per server instance so each page view is not a
// database call. A proven app address comes first: a shop's address is not proven.
type Opens = { app: boolean; slug: string | null };
const NOTHING: Opens = { app: false, slug: null };
const cache = new Map<string, Opens & { at: number }>();

async function lookUp(name: string, schema: string, host: string): Promise<unknown> {
  const res = await fetch(`${SUPABASE_URL}/rest/v1/rpc/${name}`, {
    method: 'POST',
    headers: { apikey: SUPABASE_KEY || '', Authorization: `Bearer ${SUPABASE_KEY}`, 'Content-Type': 'application/json', 'Content-Profile': schema },
    body: JSON.stringify({ p_host: host }),
    signal: AbortSignal.timeout(3000)
  });
  return res.ok ? res.json() : null;
}

async function opensFor(host: string): Promise<Opens> {
  const hit = cache.get(host);
  if (hit && Date.now() - hit.at < 60_000) return hit;
  let opens = NOTHING;
  try {
    const [company, slug] = await Promise.all([lookUp('app_by_domain', 'public', host), lookUp('shop_by_domain', 'commerce', host)]);
    if (company) opens = { app: true, slug: null };
    else if (typeof slug === 'string' && /^[a-z0-9-]{3,40}$/.test(slug)) opens = { app: false, slug };
  } catch {
    return hit ?? NOTHING;
  }
  if (cache.size > 5000) cache.clear();
  cache.set(host, { ...opens, at: Date.now() });
  return opens;
}

export async function proxy(req: NextRequest, event: NextFetchEvent) {
  const defer = (work: Promise<unknown>) => event.waitUntil(work);
  const host = (req.headers.get('x-forwarded-host') || req.headers.get('host') || '').toLowerCase().split(',')[0].trim();
  const { pathname } = req.nextUrl;

  const isFile = /\.[a-z0-9]{2,5}$/i.test(pathname);
  const { app: ownAddress, slug } = !host || APP_HOSTS.test(host) ? { app: true, slug: null } : await opensFor(host.replace(/:\d+$/, ''));
  if (!ownAddress) {
    if (pathname.startsWith('/_next') || pathname.startsWith('/api/') || pathname.startsWith('/shop/') || isFile) {
      return (await shieldCheck(req, defer)) || NextResponse.next();
    }
    const stopped = await shieldCheck(req, defer, slug);
    if (stopped) return stopped;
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

  if (host.startsWith('api.') && APP_HOSTS.test(host) && pathname === '/') {
    const url = req.nextUrl.clone();
    url.pathname = '/developers';
    return NextResponse.rewrite(url);
  }
  return NextResponse.next();
}

// Everything except Next's own files and static assets
export const config = { matcher: ['/((?!_next/static|_next/image|favicon.ico|sw.js|icons/).*)'] };
