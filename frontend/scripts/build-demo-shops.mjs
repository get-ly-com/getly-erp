// Builds SQL for 100 live demo shops, one per industry kit (get-ly.com/store/demo-<industry>).
// Inputs (scripts/demo-shops): products-1..4.json (sample products), picks-1..4.json (photos checked by eye),
// plus lib/shopKits.ts and lib/shopThemes.ts. Output: demo-shops/sql/shops-1..4.sql, and gallery.json for the
// get-ly.com gallery page.
// Each demo company: name contains "demo" and has NO members, so it never counts as a real company
// (intelligence.is_real_company, platform_traction) and nobody can sign in to it. Also listed in
// intelligence.peer_excluded. Safe to re-run: an existing demo-<key> shop is skipped.
// Run: node frontend/scripts/build-demo-shops.mjs
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const here = dirname(fileURLToPath(import.meta.url));
const dir = join(here, 'demo-shops');
const kits = JSON.parse(readFileSync(join(here, '..', 'lib', 'shopKits.ts'), 'utf8').split('SHOP_KITS: ShopKit[] = ')[1].trim().replace(/;$/, ''));
const themes = Object.fromEntries(readFileSync(join(here, '..', 'lib', 'shopThemes.ts'), 'utf8').split('`')[1].trim().split('\n').map((r) => r.split('|')).map((r) => [r[0], r]));
const products = {};
const picks = {};
for (const i of [1, 2, 3, 4]) {
  Object.assign(products, JSON.parse(readFileSync(join(dir, `products-${i}.json`), 'utf8')));
  Object.assign(picks, JSON.parse(readFileSync(join(dir, `picks-${i}.json`), 'utf8')));
}
// One theme per shop (demo-shops/theme-map.json) and each shop's own name, guide, steps and page order (unique-*.json)
let themeMap = {}; try { themeMap = JSON.parse(readFileSync(join(dir, 'theme-map.json'), 'utf8')); } catch { /* kit themes */ }
const unique = {};
for (const i of [1, 2, 3, 4]) { try { Object.assign(unique, JSON.parse(readFileSync(join(dir, `unique-${i}.json`), 'utf8'))); } catch { /* not written yet */ } }
const photo = (q, w = 1200) => { const id = picks[(q || '').trim().toLowerCase()]; return id ? `https://images.unsplash.com/photo-${id}?w=${w}&q=80&auto=format&fit=crop` : null; };
const lit = (v) => (v == null ? 'NULL' : `'${String(v).replace(/'/g, "''")}'`);
const json = (v) => `$j$${JSON.stringify(v)}$j$::jsonb`;

const fails = [];
const gallery = [];
const data = [];
const blocks = kits.map((k) => {
  const p = products[k.key];
  const themeKey = themeMap[k.key] || k.theme;
  const t = themes[themeKey];
  const u = unique[k.key] || null;
  if (!p || !t) { fails.push(`${k.key}: missing products or theme`); return ''; }
  const slug = `demo-${k.key}`;
  if (!/^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$/.test(slug)) fails.push(`${slug}: bad slug`);
  const shop = u?.brand || k.name;
  const hero = photo(p.hero_photo, 2000) || photo(p.products[0]?.photo, 2000);
  // The block this industry's shoppers need first comes straight after the welcome: a buying guide, how it works,
  // collections or best sellers. The guide sits next to a product photo from this shop.
  const guidePic = p.products.map((x) => photo(x.photo)).filter(Boolean)[1] || null;
  const blocks = {
    guide: u?.guide ? { id: 'kit-guide', type: guidePic ? 'image_text' : 'text', title: u.guide.title, text: u.guide.text, ...(guidePic ? { image_url: guidePic } : {}) } : null,
    steps: u?.steps ? { id: 'kit-steps', type: 'steps', title: u.steps.title, cards: u.steps.cards } : null,
    collections: { id: 'kit-collections', type: 'collections', title: 'Shop by collection' },
    featured: { id: 'kit-best', type: 'featured', title: 'Best sellers' }
  };
  const lead = u && blocks[u.lead] ? u.lead : 'collections';
  const middle = [lead, ...['collections', 'featured', 'guide', 'steps'].filter((x) => x !== lead)].map((x) => blocks[x]).filter(Boolean);
  const sections = [
    { id: 'kit-hero', type: 'hero', title: k.hero.title, text: k.hero.text, button: k.hero.button, align: 'left', ...(hero ? { image_url: hero } : {}) },
    { id: 'kit-trust', type: 'trust', items: k.trust },
    ...middle.slice(0, 2),
    { id: 'kit-why', type: 'features', title: `Why shop with ${shop}`, cards: k.features },
    ...middle.slice(2),
    { id: 'products', type: 'products', title: 'All products' },
    { id: 'kit-faq', type: 'faq', title: 'Questions', faqs: k.faq },
    { id: 'kit-cta', type: 'cta', title: k.cta.title, text: k.cta.text, button: k.cta.button }
  ];
  if (/\[[^\]"\\]{2,80}\]/.test(JSON.stringify(sections))) fails.push(`${k.key}: blank in sections`);
  const [, , , brand, bg, text, font, corners, heroStyle, density, cards, ph, header, grid, card, pdp, type, btn] = t;
  const theme = { preset: themeKey, kit: k.key, background: bg, text, font, corners, hero: heroStyle, density, cards, photo: ph, header, grid, card, pdp, type, btn,
    announcement: 'Demo shop by Get-ly. Browse freely; orders here are not shipped.', sections };
  const sub = k.buy.subscribe;
  const rows = p.products.map((x, n) => {
    if (!k.collections.includes(x.collection)) fails.push(`${k.key}: unknown collection ${x.collection}`);
    const img = photo(x.photo);
    return `('${x.collection.replace(/'/g, "''")}', ${lit(`DEMO-${k.n}-${n + 1}`)}, ${lit(x.name)}, ${Number(x.price).toFixed(2)}, ${lit(x.description)}, ${!!(x.subscribe && sub)}, ${!!(x.preorder && k.buy.preorder)}, ${lit(img)})`;
  });
  data.push({ slug, tenant: `Demo shop: ${k.name} (Get-ly demo, safe to delete)`, shop, brand,
    about: `${u?.tagline ? `${u.tagline} ` : ''}A Get-ly demo shop for ${k.name.toLowerCase()}: browse freely, orders here are not shipped.`, theme, sections,
    sub: sub ? { discount: sub.discount, every: sub.every } : null,
    products: p.products.map((x, n) => ({ col: x.collection, sku: `DEMO-${k.n}-${n + 1}`, name: x.name, price: Number(Number(x.price).toFixed(2)), descr: x.description,
      sub: !!(x.subscribe && sub), pre: !!(x.preorder && k.buy.preorder), img: photo(x.photo) })) });
  gallery.push({ key: k.key, slug, name: k.name, group: k.group, hero: hero ? hero.replace('w=2000', 'w=800') : null, title: k.hero.title, theme: LIBNAME(themeKey), brand: shop, tagline: u?.tagline || '', subscribe: !!sub, preorder: k.buy.preorder,
    photos: p.products.map((x) => photo(x.photo, 400)).filter(Boolean).slice(0, 3) });
  return `
-- ${k.n}. ${k.name}
DO $do$
DECLARE t uuid; c uuid; it uuid; r record; n int := 0;
BEGIN
  IF EXISTS (SELECT 1 FROM commerce.settings WHERE slug = ${lit(slug)}) THEN RETURN; END IF;
  INSERT INTO public.tenants (name) VALUES (${lit(`Demo shop: ${k.name} (Get-ly demo, safe to delete)`)}) RETURNING id INTO t;
  INSERT INTO intelligence.peer_excluded (tenant_id, reason) VALUES (t, 'Get-ly industry demo shop') ON CONFLICT DO NOTHING;
  INSERT INTO commerce.settings (tenant_id, shop_name, slug, enabled, currency, pay_on_delivery, bank_transfer, delivery_enabled, about, brand_color, theme)
  VALUES (t, ${lit(shop)}, ${lit(slug)}, true, 'USD', true, false, true,
    ${lit(`A Get-ly demo shop for ${k.name.toLowerCase()}. Browse freely; orders here are not shipped.`)}, ${lit(brand)},
    ${json(theme)} || jsonb_build_object('sections', commerce.clean_sections(${json(sections)})));
  FOR r IN SELECT * FROM (VALUES
    ${rows.join(',\n    ')}) v(col, sku, name, price, descr, sub, pre, img)
  LOOP
    n := n + 1;
    SELECT id INTO c FROM commerce.collections WHERE tenant_id = t AND name = r.col;
    IF c IS NULL THEN
      INSERT INTO commerce.collections (tenant_id, slug, name, sort, online, image_url) VALUES (t, commerce.sf_slugify(r.col), r.col, n, true, r.img) RETURNING id INTO c;
    END IF;
    INSERT INTO inventory.items (tenant_id, sku, name, price, quantity) VALUES (t, r.sku, r.name, r.price, CASE WHEN r.pre THEN 0 ELSE 40 END) RETURNING id INTO it;
    INSERT INTO commerce.products (tenant_id, item_id, online, sort, description, photo_url, subscribe, subscribe_discount, subscribe_every, preorder, preorder_ships_on, preorder_note)
      VALUES (t, it, true, n, r.descr, r.img, r.sub, CASE WHEN r.sub THEN ${sub ? sub.discount : 0} ELSE 0 END, ${sub ? `ARRAY[${sub.every.map(lit).join(',')}]` : "ARRAY['month:1']"},
        r.pre, CASE WHEN r.pre THEN current_date + 30 END, CASE WHEN r.pre THEN 'New release. Pre-order now and we send it as soon as it lands.' END);
    INSERT INTO commerce.collection_items (collection_id, item_id, tenant_id, sort) VALUES (c, it, t, 0);
    c := NULL;
  END LOOP;
END $do$;`;
});

function LIBNAME(key) { const r = themes[key]; return r ? r[1] : key; }

if (fails.length) { console.error('Demo shops failed:\n' + fails.join('\n')); process.exit(1); }
mkdirSync(join(dir, 'sql'), { recursive: true });
for (let i = 0; i < 4; i++) writeFileSync(join(dir, 'sql', `shops-${i + 1}.sql`), blocks.slice(i * 25, i * 25 + 25).join('\n'));
writeFileSync(join(dir, 'gallery.json'), JSON.stringify(gallery));
writeFileSync(join(dir, 'data.json'), JSON.stringify(data));
const withPhoto = Object.values(products).flatMap((p) => p.products).filter((x) => photo(x.photo)).length;
console.log(`100 demo shops ready: ${withPhoto} of ${Object.values(products).flatMap((p) => p.products).length} products have a checked photo, ${gallery.filter((g) => g.hero).length} banners.`);
