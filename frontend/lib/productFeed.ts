// Product feed for Google Merchant Center, Meta (Facebook and Instagram shops) and TikTok Shop catalogues.
// All three read the Google product feed format (RSS 2.0 with the g: namespace); CSV is offered for tools
// that want a spreadsheet. Built from commerce.shop_info, so it only ever lists what the shop already shows
// in public. No imports, so it can be tested on its own.

export type FeedShop = {
  name: string; slug: string; currency: string; about?: string | null;
  products: FeedProduct[];
  collections?: { id: string; name: string }[];
};
type Offer = { was: number | null; sale_ends: string | null; preorder: unknown | null } | null | undefined;
type FeedVariant = { id: string; title: string; price: number; available: number; offer?: Offer };
export type FeedProduct = {
  id: string; key?: string; name: string; sku?: string; price: number; description?: string; photo_url?: string; images?: string[];
  available: number; offer?: Offer; variants?: FeedVariant[] | null; collections?: string[]; bundle?: unknown;
};
export type FeedItem = {
  id: string; group: string | null; title: string; description: string; link: string; image: string; extra_images: string[];
  availability: 'in_stock' | 'out_of_stock' | 'preorder'; price: string; sale_price: string | null; sale_end: string | null;
  brand: string; mpn: string | null; product_type: string | null;
};

const MAX_TEXT = 5000;
const money = (n: number, currency: string) => `${Number(n || 0).toFixed(2)} ${currency}`;
const clean = (s: string | null | undefined, max: number) => String(s || '').replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g, '').replace(/\s+/g, ' ').trim().slice(0, max);
const absolute = (url: string | undefined, origin: string) => {
  if (!url) return '';
  if (/^https:\/\//i.test(url)) return url;
  if (url.startsWith('/')) return `${origin}${url}`;
  return '';
};

function availability(available: number, offer: Offer): FeedItem['availability'] {
  if (available > 0) return 'in_stock';
  return offer && (offer as any).preorder ? 'preorder' : 'out_of_stock';
}

// Price and sale: the feed's price is the regular price; while a sale is on, sale_price is what the shop charges
function prices(price: number, offer: Offer, currency: string) {
  const was = offer?.was && Number(offer.was) > Number(price) ? Number(offer.was) : null;
  return was
    ? { price: money(was, currency), sale_price: money(price, currency), sale_end: offer?.sale_ends || null }
    : { price: money(price, currency), sale_price: null, sale_end: null };
}

export function feedItems(shop: FeedShop, origin: string): FeedItem[] {
  const out: FeedItem[] = [];
  const base = `${origin}/shop/${shop.slug}`;
  const collectionName = new Map((shop.collections || []).map((c) => [c.id, c.name]));
  for (const p of shop.products || []) {
    const photos = [p.photo_url, ...(p.images || [])].map((u) => absolute(u, origin)).filter(Boolean);
    // Shopping ads need a picture; products without one are left out rather than rejected by the channel
    if (!photos.length || !(Number(p.price) >= 0)) continue;
    const link = `${base}/p/${encodeURIComponent((p.key || p.id).toLowerCase())}`;
    const common = {
      title: clean(p.name, 150),
      description: clean(p.description || p.name, MAX_TEXT),
      image: photos[0], extra_images: [...new Set(photos.slice(1))].slice(0, 10),
      brand: clean(shop.name, 70),
      product_type: clean(collectionName.get(p.collections?.[0] || '') || '', 750) || null
    };
    if (p.variants?.length) {
      for (const v of p.variants) {
        out.push({ ...common, id: clean(v.id, 50), group: clean(p.id, 50), title: clean(`${p.name} - ${v.title}`, 150), link: `${link}?v=${encodeURIComponent(v.id)}`,
          availability: availability(Number(v.available), v.offer ?? p.offer), ...prices(Number(v.price), v.offer ?? null, shop.currency), mpn: null });
      }
    } else {
      out.push({ ...common, id: clean(p.id, 50), group: null, link, availability: availability(Number(p.available), p.offer),
        ...prices(Number(p.price), p.offer, shop.currency), mpn: p.sku ? clean(p.sku, 70) : null });
    }
  }
  return out;
}

const xml = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&apos;');
const tag = (name: string, value: string | null | undefined) => (value ? `<g:${name}>${xml(value)}</g:${name}>` : '');

export function feedXml(shop: FeedShop, items: FeedItem[], origin: string): string {
  const rows = items.map((i) => [
    '<item>',
    tag('id', i.id), tag('item_group_id', i.group), tag('title', i.title), tag('description', i.description),
    tag('link', i.link), tag('image_link', i.image), ...i.extra_images.map((u) => tag('additional_image_link', u)),
    tag('availability', i.availability), tag('price', i.price), tag('sale_price', i.sale_price),
    i.sale_price && i.sale_end ? tag('sale_price_effective_date', `${new Date().toISOString().slice(0, 10)}/${i.sale_end}`) : '',
    tag('condition', 'new'), tag('brand', i.brand), tag('mpn', i.mpn), tag('identifier_exists', i.mpn ? 'yes' : 'no'),
    tag('product_type', i.product_type),
    '</item>'
  ].filter(Boolean).join(''));
  return `<?xml version="1.0" encoding="UTF-8"?>\n<rss version="2.0" xmlns:g="http://base.google.com/ns/1.0"><channel>`
    + `<title>${xml(clean(shop.name, 150))}</title><link>${xml(`${origin}/shop/${shop.slug}`)}</link>`
    + `<description>${xml(clean(shop.about || shop.name, 500))}</description>\n${rows.join('\n')}\n</channel></rss>\n`;
}

const csvCell = (v: string | null | undefined) => {
  let s = String(v ?? '');
  if (/^[=+\-@\t\r]/.test(s)) s = `'${s}`;          // never a formula when opened in a spreadsheet
  return /[",\n\r]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
};

export function feedCsv(items: FeedItem[]): string {
  const head = ['id', 'item_group_id', 'title', 'description', 'availability', 'condition', 'price', 'sale_price', 'link', 'image_link', 'additional_image_link', 'brand', 'mpn', 'product_type'];
  const rows = items.map((i) => [i.id, i.group, i.title, i.description, i.availability, 'new', i.price, i.sale_price, i.link, i.image, i.extra_images.join(','), i.brand, i.mpn, i.product_type].map(csvCell).join(','));
  return `${head.join(',')}\n${rows.join('\n')}\n`;
}
