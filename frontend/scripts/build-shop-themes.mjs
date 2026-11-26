// Builds lib/shopThemes.ts: 100 shop themes = 20 store layouts studied on Mobbin x 5 palettes that suit each one.
// Every theme is a full set: header, home, product grid, product page, bag, checkout, confirmation and the
// after-sale pages all read the same settings. Fails if any theme misses WCAG contrast.
// Run: node frontend/scripts/build-shop-themes.mjs
import { writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

// key | name | suits | font | corners | hero | density | cards | photo | header | grid | card | pdp | type | btn | screens studied
const LAYOUTS = `
luxury-quiet|Quiet luxury|Skincare, perfume and premium goods|serif|square|center|spacious|flat|portrait|centre|3|under|split|editorial|square|2
editorial-drawer|Editorial menu|Fashion and home labels with strong photos|serif|square|plain|spacious|flat|portrait|drawer|4|under|stacked|editorial|square|2
bold-block|Bold block|Direct-to-consumer care and grooming brands|system|square|bold|roomy|flat|square|left|4|under|split|grotesk|square|2
drop-dark|Night drop|Streetwear and limited drops|mono|square|bold|compact|flat|square|minimal|3|under|wide|technical|square|2
high-street|High-street grid|Clothing shops with a big catalogue|system|square|plain|compact|flat|portrait|minimal|4|under|split|grotesk|square|2
gallery-scroll|Gallery scroll|Bags, accessories and small fashion labels|system|square|plain|roomy|flat|portrait|centre|3|under|wide|grotesk|pill|1
floating-panel|Floating buy panel|Outerwear and premium clothing|system|round|banner|spacious|elevated|portrait|minimal|2|overlay|wide|grotesk|pill|1
grocery-quick|Quick basket|Grocery, convenience and pharmacy delivery|rounded|round|banner|compact|framed|square|left|5|under|stacked|soft|pill|2
menu-rows|Menu rows|Restaurants, bakeries and cafes|rounded|soft|banner|roomy|flat|square|left|2|list|stacked|soft|pill|2
deal-rows|Deal rows|Snacks, imports and discount shops|system|soft|plain|compact|flat|square|drawer|2|list|split|grotesk|soft|2
marketplace-dense|Marketplace dense|Multi-brand stores and resellers|system|soft|center|compact|flat|square|left|5|under|split|grotesk|soft|2
tech-showcase|Tech showcase|Electronics, hardware and gear|system|soft|bold|spacious|flat|landscape|left|2|under|split|grotesk|pill|2
pastel-pop|Pastel pop|Merch, kids and toys|rounded|round|bold|roomy|flat|portrait|left|3|under|stacked|soft|pill|2
zine-mono|Zine mono|Coffee roasters and indie makers|mono|round|bold|roomy|flat|square|centre|4|under|stacked|technical|pill|1
lookbook-tiles|Lookbook tiles|Fashion edits, gift and lifestyle stores|system|square|banner|compact|flat|portrait|minimal|2|overlay|stacked|grotesk|square|2
swatch-grid|Swatch grid|Cosmetics and products with many shades|system|square|plain|compact|framed|portrait|centre|4|under|split|grotesk|square|1
market-editorial|Market editorial|Organic food, zero-waste shops and delis|serif|round|bold|roomy|flat|square|left|3|overlay|split|editorial|pill|1
gift-soft|Soft gifting|Cards, flowers and gift boxes|serif|round|center|roomy|elevated|portrait|drawer|5|under|stacked|editorial|pill|2
print-studio|Print studio|Print on demand and stationery|rounded|soft|center|roomy|flat|square|left|4|under|stacked|soft|soft|2
collectible-spec|Collectible spec|Art prints, books, digital goods and collectibles|system|square|plain|spacious|flat|square|drawer|3|under|stacked|technical|square|2
`;

// name: brand / background / text
const PALETTES = {
  'Ink Paper': ['#111111', '#ffffff', '#111111'],
  'Slate Bone': ['#2f3e46', '#f1f4f6', '#1f2a30'],
  'Champagne': ['#8c6a43', '#faf7f2', '#1c1a17'],
  'Gold Noir': ['#c9a54c', '#111111', '#f5f0e6'],
  'Acid Night': ['#39ff14', '#0b0b0b', '#f2f2f2'],
  'Tomato Market': ['#d63f17', '#f7f4ef', '#1e1e1e'],
  'Berry Block': ['#8a1538', '#ffffff', '#1a1a1a'],
  'Fresh Green': ['#0c831f', '#ffffff', '#1a1a1a'],
  'Basket Orange': ['#c2410c', '#fff6ef', '#222222'],
  'Cookie Pink': ['#c2265e', '#fff1f5', '#2b1b22'],
  'Lilac': ['#6a4bff', '#f4f1ff', '#24203a'],
  'Sunny Zine': ['#111111', '#fff27a', '#111111'],
  'Cobalt Tech': ['#0a3dff', '#f5f5f7', '#0f1115'],
  'Clinic Blue': ['#1f6feb', '#f6f9fc', '#0e1b2c'],
  'Olive Outdoor': ['#4b5b3a', '#ecece8', '#1d2118'],
  'Sage Florist': ['#557560', '#f7f5f0', '#22302a'],
  'Night Blue': ['#60a5fa', '#0f1115', '#e6edf3'],
  'Cream Rust': ['#9a3412', '#f3ead8', '#2b1d10'],
  'Mint': ['#047857', '#f0fdf7', '#052e1f'],
  'Plum': ['#c084fc', '#160f1d', '#f2eaf8'],
  'Red Night': ['#ff5a5a', '#0b0b0b', '#f5f5f5']
};

const PICKS = {
  'luxury-quiet': ['Champagne', 'Slate Bone', 'Gold Noir', 'Ink Paper', 'Sage Florist'],
  'editorial-drawer': ['Ink Paper', 'Champagne', 'Cream Rust', 'Slate Bone', 'Plum'],
  'bold-block': ['Berry Block', 'Tomato Market', 'Cobalt Tech', 'Ink Paper', 'Basket Orange'],
  'drop-dark': ['Acid Night', 'Gold Noir', 'Night Blue', 'Plum', 'Red Night'],
  'high-street': ['Ink Paper', 'Berry Block', 'Slate Bone', 'Cobalt Tech', 'Olive Outdoor'],
  'gallery-scroll': ['Slate Bone', 'Olive Outdoor', 'Champagne', 'Ink Paper', 'Sage Florist'],
  'floating-panel': ['Olive Outdoor', 'Slate Bone', 'Ink Paper', 'Night Blue', 'Champagne'],
  'grocery-quick': ['Fresh Green', 'Basket Orange', 'Clinic Blue', 'Mint', 'Tomato Market'],
  'menu-rows': ['Basket Orange', 'Cookie Pink', 'Tomato Market', 'Fresh Green', 'Cream Rust'],
  'deal-rows': ['Basket Orange', 'Cobalt Tech', 'Fresh Green', 'Berry Block', 'Sunny Zine'],
  'marketplace-dense': ['Fresh Green', 'Cobalt Tech', 'Basket Orange', 'Clinic Blue', 'Ink Paper'],
  'tech-showcase': ['Cobalt Tech', 'Clinic Blue', 'Night Blue', 'Ink Paper', 'Acid Night'],
  'pastel-pop': ['Lilac', 'Cookie Pink', 'Mint', 'Sunny Zine', 'Basket Orange'],
  'zine-mono': ['Sunny Zine', 'Ink Paper', 'Acid Night', 'Cream Rust', 'Lilac'],
  'lookbook-tiles': ['Gold Noir', 'Ink Paper', 'Champagne', 'Plum', 'Slate Bone'],
  'swatch-grid': ['Ink Paper', 'Berry Block', 'Cookie Pink', 'Champagne', 'Lilac'],
  'market-editorial': ['Tomato Market', 'Sage Florist', 'Fresh Green', 'Cream Rust', 'Olive Outdoor'],
  'gift-soft': ['Cookie Pink', 'Sage Florist', 'Champagne', 'Lilac', 'Plum'],
  'print-studio': ['Lilac', 'Cobalt Tech', 'Sunny Zine', 'Mint', 'Cookie Pink'],
  'collectible-spec': ['Ink Paper', 'Night Blue', 'Slate Bone', 'Gold Noir', 'Cream Rust']
};

const lum = (hex) => {
  const n = parseInt(hex.slice(1), 16);
  const ch = [(n >> 16) & 255, (n >> 8) & 255, n & 255].map((c) => { const v = c / 255; return v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4; });
  return 0.2126 * ch[0] + 0.7152 * ch[1] + 0.0722 * ch[2];
};
const ratio = (a, b) => { const [x, y] = [lum(a), lum(b)].sort((p, q) => q - p); return (x + 0.05) / (y + 0.05); };
const label = (hex) => Math.max(ratio(hex, '#ffffff'), ratio(hex, '#111111'));

const rows = [];
const names = {};
const fails = [];
const keys = new Set();
for (const line of LAYOUTS.trim().split('\n')) {
  const [key, name, suits, font, corners, hero, density, cards, photo, header, grid, card, pdp, type, btn] = line.split('|');
  names[key] = name;
  const picks = PICKS[key];
  if (!picks || picks.length !== 5) fails.push(`${key}: needs 5 palettes`);
  for (const pal of picks || []) {
    const c = PALETTES[pal];
    if (!c) { fails.push(`${key}: no palette ${pal}`); continue; }
    const [brand, bg, text] = c;
    const t = ratio(text, bg), b = ratio(brand, bg), l = label(brand);
    if (t < 4.5 || b < 3 || l < 4.5) fails.push(`${key}/${pal}: text ${t.toFixed(2)} button ${b.toFixed(2)} label ${l.toFixed(2)}`);
    const k = `${key}-${pal.toLowerCase().replace(/\s+/g, '-')}`;
    if (keys.has(k)) fails.push(`duplicate ${k}`);
    keys.add(k);
    rows.push([k, `${pal} ${name.charAt(0).toLowerCase()}${name.slice(1)}`, `${suits}.`, brand, bg, text, font, corners, hero, density, cards, photo, header, grid, card, pdp, type, btn].join('|'));
  }
}
if (rows.length !== 100) fails.push(`expected 100 themes, got ${rows.length}`);
if (fails.length) { console.error('Theme library failed:\n' + fails.join('\n')); process.exit(1); }

const out = `import type { ShopTheme } from '@/lib/shopTheme';

// The theme library: 100 complete shop themes. Generated by scripts/build-shop-themes.mjs; edit that, not this.
// 20 store layouts studied from top shops on Mobbin (home, collection grid, product page, bag and checkout screens),
// each in 5 palettes that suit it. A theme sets the header, products per row, card style, product page layout,
// heading face and button shape as well as colours and type, and every page a shopper sees reads it:
// home, shop grid, product page, bag, checkout, order confirmation, tracking, collect, returns, reviews,
// card payment and the subscription manage page. Generic patterns only: no brand's name, logo or trade dress.
// Every theme passes WCAG contrast (text 4.5:1, buttons 3:1, button labels 4.5:1), checked by the script.

export type LibraryTheme = { key: string; name: string; line: string; layout: string; kind: 'pattern'; theme: ShopTheme };

// key | name | line | brand | background | text | font | corners | hero | density | cards | photo | header | grid | card | pdp | type | btn
const ROWS = \`
${rows.join('\n')}
\`;

// The 20 store layouts by key
export const LAYOUT_NAMES: Record<string, string> = ${JSON.stringify(names)};

export const LIBRARY: LibraryTheme[] = ROWS.trim().split('\\n').map((row) => {
  const [key, name, desc, brand_color, background, text, font, corners, hero, density, cards, photo, header, grid, card, pdp, type, btn] = row.split('|');
  return {
    key, name, line: desc, layout: key.split('-').slice(0, 2).join('-'), kind: 'pattern' as const,
    theme: { brand_color, background, text, font, corners, hero, density, cards, photo, header, grid, card, pdp, type, btn } as ShopTheme
  };
});
`;
const here = dirname(fileURLToPath(import.meta.url));
writeFileSync(join(here, '..', 'lib', 'shopThemes.ts'), out);
console.log(`Wrote ${rows.length} themes, all pass contrast.`);
