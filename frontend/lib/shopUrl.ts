import { useEffect, useState } from 'react';

// Where the public shop lives, so links keep the address the shopper came in on:
//   app.get-ly.com/shop/<slug>   the original address
//   get-ly.com/store/<slug>      the public address (get-ly.com passes /store on to this app)
//   shop.brand.com               the company's own domain (proxy.ts maps the host to the shop)
export const APP_HOSTS = /^(app\.get-ly\.com|api\.get-ly\.com|get-ly\.com|www\.get-ly\.com|localhost|127\.0\.0\.1|[a-z0-9-]+\.vercel\.app)(:\d+)?$/i;

export function shopBaseFor(slug: string, host: string, pathname: string) {
  if (pathname.startsWith('/store/')) return `/store/${slug}`;
  if (!APP_HOSTS.test(host) && !pathname.startsWith('/shop/')) return '';
  return `/shop/${slug}`;
}

// Base path for links inside the shop. Starts as /shop/<slug> (what the server renders) and switches after load.
export function useShopBase(slug: string) {
  const [base, setBase] = useState(`/shop/${slug}`);
  useEffect(() => {
    if (slug) setBase(shopBaseFor(slug, window.location.host, window.location.pathname));
  }, [slug]);
  return { base, home: base || '/' };
}

// The public link to share for a shop
export const publicShopUrl = (slug: string, domain?: string | null, live?: boolean) =>
  domain && live ? `https://${domain}` : `https://get-ly.com/store/${slug}`;
