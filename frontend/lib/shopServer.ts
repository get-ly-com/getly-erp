import type { GetServerSideProps } from 'next';

// Server side only: what search engines and link previews need for a web shop page (commerce.shop_page_meta).
// Uses the anon key, like lib/serverRpc.ts, but in the commerce schema. The function only returns what the
// public shop already shows.

const BASE = (process.env.NEXT_PUBLIC_SUPABASE_URL || '').replace(/\/+$/, '');
const KEY = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '';
const SLUG = /^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$/;
const PAGE_KEY = /^[a-z0-9][a-z0-9-]{0,63}$/;

export type ShopMeta = {
  shop: { name: string; slug: string; about: string | null; logo_url: string | null; currency: string };
  kind?: 'shop' | 'product' | 'collection';
  key?: string;
  name?: string;
  sku?: string | null;
  title?: string;
  description?: string | null;
  image?: string | null;
  price?: number;
  available?: boolean;
  missing?: boolean;
};

export type StorefrontProps = { meta: ShopMeta | null; url: string };

async function shopMeta(slug: string, product: string | null, collection: string | null): Promise<ShopMeta | null> {
  if (!BASE || !KEY) return null;
  try {
    const response = await fetch(`${BASE}/rest/v1/rpc/shop_page_meta`, {
      method: 'POST',
      headers: {
        apikey: KEY,
        Authorization: `Bearer ${KEY}`,
        'Content-Type': 'application/json',
        'Content-Profile': 'commerce',
        'Accept-Profile': 'commerce',
        Accept: 'application/json'
      },
      body: JSON.stringify({ p_slug: slug, p_product: product, p_collection: collection }),
      signal: AbortSignal.timeout(8000)
    });
    if (!response.ok) return null;
    return (await response.json()) as ShopMeta | null;
  } catch {
    return null;
  }
}

const first = (value: string | string[] | undefined) => (Array.isArray(value) ? value[0] : value) || '';

// getServerSideProps for the shop, a product page or a collection page. A product or collection that is not on
// the shop is a 404; a shop that is closed still renders, and the page says so.
export const storefrontProps = (kind: 'shop' | 'product' | 'collection'): GetServerSideProps<StorefrontProps> => async ({ params, req, res }) => {
  const slug = String(params?.slug || '').toLowerCase();
  if (!SLUG.test(slug)) return { notFound: true };
  const key = kind === 'product' ? String(params?.product || '').toLowerCase() : kind === 'collection' ? String(params?.collection || '').toLowerCase() : '';
  if (kind !== 'shop' && !PAGE_KEY.test(key)) return { notFound: true };
  const meta = await shopMeta(slug, kind === 'product' ? key : null, kind === 'collection' ? key : null);
  if (meta?.missing) return { notFound: true };
  const host = first(req.headers['x-forwarded-host']) || req.headers.host || '';
  const proto = first(req.headers['x-forwarded-proto']).split(',')[0] || 'https';
  const path = kind === 'product' ? `/shop/${slug}/p/${key}` : kind === 'collection' ? `/shop/${slug}/c/${key}` : `/shop/${slug}`;
  res.setHeader('Cache-Control', 'public, s-maxage=60, stale-while-revalidate=300');
  return { props: { meta: meta || null, url: host ? `${proto}://${host}${path}` : path } };
};
