import type { ShopTheme } from '@/lib/shopTheme';

// The theme library: 100 ready-made looks for the online shop, built from 10 store layouts found in Mobbin's
// best-practice store studies (marketplace grid, promo tiles, editorial lookbook, product-first, filter catalogue,
// gallery and reviews, phone thumb grid, lifestyle banner, bold drop, quiet detail) crossed with 10 palettes.
// Generic patterns only: no brand's name, logo or trade dress. Every theme passes WCAG contrast
// (text 4.5:1 on the background, buttons 3:1), checked when the library is generated.

export type LibraryTheme = { key: string; name: string; line: string; kind: 'pattern'; theme: ShopTheme };

// key | name | line | brand | background | text | font | corners | hero | density | cards | photo
const ROWS = `
marketplace-grid-ivory|Ivory Marketplace grid|Five-up grid of square photos. Fast to scan a big catalogue. The pattern used by high-volume marketplaces.|#8c2f39|#fbf8f3|#231f20|serif|soft|plain|compact|flat|square
marketplace-grid-paper|Paper Marketplace grid|Five-up grid of square photos. Fast to scan a big catalogue. The pattern used by high-volume marketplaces.|#7a3e1d|#f7f3ea|#2a2118|serif|square|plain|compact|flat|square
marketplace-grid-mono|Mono Marketplace grid|Five-up grid of square photos. Fast to scan a big catalogue. The pattern used by high-volume marketplaces.|#111111|#ffffff|#111111|system|square|plain|compact|flat|square
marketplace-grid-slate|Slate Marketplace grid|Five-up grid of square photos. Fast to scan a big catalogue. The pattern used by high-volume marketplaces.|#2563eb|#f4f5f7|#1c1c1e|system|round|plain|compact|flat|square
marketplace-grid-blush|Blush Marketplace grid|Five-up grid of square photos. Fast to scan a big catalogue. The pattern used by high-volume marketplaces.|#be185d|#fff5f7|#3b0a1e|rounded|round|plain|compact|flat|square
marketplace-grid-sage|Sage Marketplace grid|Five-up grid of square photos. Fast to scan a big catalogue. The pattern used by high-volume marketplaces.|#4d7c0f|#f7f8f2|#1f2a14|rounded|soft|plain|compact|flat|square
marketplace-grid-sand|Sand Marketplace grid|Five-up grid of square photos. Fast to scan a big catalogue. The pattern used by high-volume marketplaces.|#a16207|#faf6ee|#292116|serif|soft|plain|compact|flat|square
marketplace-grid-night|Night Marketplace grid|Five-up grid of square photos. Fast to scan a big catalogue. The pattern used by high-volume marketplaces.|#60a5fa|#0f1115|#e6edf3|system|soft|plain|compact|flat|square
marketplace-grid-lagoon|Lagoon Marketplace grid|Five-up grid of square photos. Fast to scan a big catalogue. The pattern used by high-volume marketplaces.|#0e7490|#f0f9fb|#082f38|rounded|round|plain|compact|flat|square
marketplace-grid-graphite|Graphite Marketplace grid|Five-up grid of square photos. Fast to scan a big catalogue. The pattern used by high-volume marketplaces.|#f59e0b|#1f2328|#f0f3f6|system|soft|plain|compact|flat|square
promo-tile-grid-ivory|Ivory Promo tile grid|A loud promotion banner over framed tiles. Built for sales and seasonal offers.|#8c2f39|#fbf8f3|#231f20|serif|soft|bold|roomy|framed|square
promo-tile-grid-paper|Paper Promo tile grid|A loud promotion banner over framed tiles. Built for sales and seasonal offers.|#7a3e1d|#f7f3ea|#2a2118|serif|square|bold|roomy|framed|square
promo-tile-grid-mono|Mono Promo tile grid|A loud promotion banner over framed tiles. Built for sales and seasonal offers.|#111111|#ffffff|#111111|system|square|bold|roomy|framed|square
promo-tile-grid-slate|Slate Promo tile grid|A loud promotion banner over framed tiles. Built for sales and seasonal offers.|#2563eb|#f4f5f7|#1c1c1e|system|round|bold|roomy|framed|square
promo-tile-grid-blush|Blush Promo tile grid|A loud promotion banner over framed tiles. Built for sales and seasonal offers.|#be185d|#fff5f7|#3b0a1e|rounded|round|bold|roomy|framed|square
promo-tile-grid-sage|Sage Promo tile grid|A loud promotion banner over framed tiles. Built for sales and seasonal offers.|#4d7c0f|#f7f8f2|#1f2a14|rounded|soft|bold|roomy|framed|square
promo-tile-grid-sand|Sand Promo tile grid|A loud promotion banner over framed tiles. Built for sales and seasonal offers.|#a16207|#faf6ee|#292116|serif|soft|bold|roomy|framed|square
promo-tile-grid-night|Night Promo tile grid|A loud promotion banner over framed tiles. Built for sales and seasonal offers.|#60a5fa|#0f1115|#e6edf3|system|soft|bold|roomy|framed|square
promo-tile-grid-lagoon|Lagoon Promo tile grid|A loud promotion banner over framed tiles. Built for sales and seasonal offers.|#0e7490|#f0f9fb|#082f38|rounded|round|bold|roomy|framed|square
promo-tile-grid-graphite|Graphite Promo tile grid|A loud promotion banner over framed tiles. Built for sales and seasonal offers.|#f59e0b|#1f2328|#f0f3f6|system|soft|bold|roomy|framed|square
editorial-lookbook-ivory|Ivory Editorial lookbook|Tall photos and serif-led spacing, like a printed lookbook. For fashion and home.|#8c2f39|#fbf8f3|#231f20|serif|soft|plain|spacious|flat|portrait
editorial-lookbook-paper|Paper Editorial lookbook|Tall photos and serif-led spacing, like a printed lookbook. For fashion and home.|#7a3e1d|#f7f3ea|#2a2118|serif|square|plain|spacious|flat|portrait
editorial-lookbook-mono|Mono Editorial lookbook|Tall photos and serif-led spacing, like a printed lookbook. For fashion and home.|#111111|#ffffff|#111111|system|square|plain|spacious|flat|portrait
editorial-lookbook-slate|Slate Editorial lookbook|Tall photos and serif-led spacing, like a printed lookbook. For fashion and home.|#2563eb|#f4f5f7|#1c1c1e|system|round|plain|spacious|flat|portrait
editorial-lookbook-blush|Blush Editorial lookbook|Tall photos and serif-led spacing, like a printed lookbook. For fashion and home.|#be185d|#fff5f7|#3b0a1e|rounded|round|plain|spacious|flat|portrait
editorial-lookbook-sage|Sage Editorial lookbook|Tall photos and serif-led spacing, like a printed lookbook. For fashion and home.|#4d7c0f|#f7f8f2|#1f2a14|rounded|soft|plain|spacious|flat|portrait
editorial-lookbook-sand|Sand Editorial lookbook|Tall photos and serif-led spacing, like a printed lookbook. For fashion and home.|#a16207|#faf6ee|#292116|serif|soft|plain|spacious|flat|portrait
editorial-lookbook-night|Night Editorial lookbook|Tall photos and serif-led spacing, like a printed lookbook. For fashion and home.|#60a5fa|#0f1115|#e6edf3|system|soft|plain|spacious|flat|portrait
editorial-lookbook-lagoon|Lagoon Editorial lookbook|Tall photos and serif-led spacing, like a printed lookbook. For fashion and home.|#0e7490|#f0f9fb|#082f38|rounded|round|plain|spacious|flat|portrait
editorial-lookbook-graphite|Graphite Editorial lookbook|Tall photos and serif-led spacing, like a printed lookbook. For fashion and home.|#f59e0b|#1f2328|#f0f3f6|system|soft|plain|spacious|flat|portrait
product-first-ivory|Ivory Product-first|Centred welcome, then straight to the product. Minimal chrome, clear buy path.|#8c2f39|#fbf8f3|#231f20|serif|soft|center|spacious|flat|square
product-first-paper|Paper Product-first|Centred welcome, then straight to the product. Minimal chrome, clear buy path.|#7a3e1d|#f7f3ea|#2a2118|serif|square|center|spacious|flat|square
product-first-mono|Mono Product-first|Centred welcome, then straight to the product. Minimal chrome, clear buy path.|#111111|#ffffff|#111111|system|square|center|spacious|flat|square
product-first-slate|Slate Product-first|Centred welcome, then straight to the product. Minimal chrome, clear buy path.|#2563eb|#f4f5f7|#1c1c1e|system|round|center|spacious|flat|square
product-first-blush|Blush Product-first|Centred welcome, then straight to the product. Minimal chrome, clear buy path.|#be185d|#fff5f7|#3b0a1e|rounded|round|center|spacious|flat|square
product-first-sage|Sage Product-first|Centred welcome, then straight to the product. Minimal chrome, clear buy path.|#4d7c0f|#f7f8f2|#1f2a14|rounded|soft|center|spacious|flat|square
product-first-sand|Sand Product-first|Centred welcome, then straight to the product. Minimal chrome, clear buy path.|#a16207|#faf6ee|#292116|serif|soft|center|spacious|flat|square
product-first-night|Night Product-first|Centred welcome, then straight to the product. Minimal chrome, clear buy path.|#60a5fa|#0f1115|#e6edf3|system|soft|center|spacious|flat|square
product-first-lagoon|Lagoon Product-first|Centred welcome, then straight to the product. Minimal chrome, clear buy path.|#0e7490|#f0f9fb|#082f38|rounded|round|center|spacious|flat|square
product-first-graphite|Graphite Product-first|Centred welcome, then straight to the product. Minimal chrome, clear buy path.|#f59e0b|#1f2328|#f0f3f6|system|soft|center|spacious|flat|square
filter-catalogue-ivory|Ivory Filter catalogue|Built around filtering and sorting. Framed cards that stay tidy as the list narrows.|#8c2f39|#fbf8f3|#231f20|serif|soft|plain|roomy|framed|square
filter-catalogue-paper|Paper Filter catalogue|Built around filtering and sorting. Framed cards that stay tidy as the list narrows.|#7a3e1d|#f7f3ea|#2a2118|serif|square|plain|roomy|framed|square
filter-catalogue-mono|Mono Filter catalogue|Built around filtering and sorting. Framed cards that stay tidy as the list narrows.|#111111|#ffffff|#111111|system|square|plain|roomy|framed|square
filter-catalogue-slate|Slate Filter catalogue|Built around filtering and sorting. Framed cards that stay tidy as the list narrows.|#2563eb|#f4f5f7|#1c1c1e|system|round|plain|roomy|framed|square
filter-catalogue-blush|Blush Filter catalogue|Built around filtering and sorting. Framed cards that stay tidy as the list narrows.|#be185d|#fff5f7|#3b0a1e|rounded|round|plain|roomy|framed|square
filter-catalogue-sage|Sage Filter catalogue|Built around filtering and sorting. Framed cards that stay tidy as the list narrows.|#4d7c0f|#f7f8f2|#1f2a14|rounded|soft|plain|roomy|framed|square
filter-catalogue-sand|Sand Filter catalogue|Built around filtering and sorting. Framed cards that stay tidy as the list narrows.|#a16207|#faf6ee|#292116|serif|soft|plain|roomy|framed|square
filter-catalogue-night|Night Filter catalogue|Built around filtering and sorting. Framed cards that stay tidy as the list narrows.|#60a5fa|#0f1115|#e6edf3|system|soft|plain|roomy|framed|square
filter-catalogue-lagoon|Lagoon Filter catalogue|Built around filtering and sorting. Framed cards that stay tidy as the list narrows.|#0e7490|#f0f9fb|#082f38|rounded|round|plain|roomy|framed|square
filter-catalogue-graphite|Graphite Filter catalogue|Built around filtering and sorting. Framed cards that stay tidy as the list narrows.|#f59e0b|#1f2328|#f0f3f6|system|soft|plain|roomy|framed|square
gallery-and-reviews-ivory|Ivory Gallery and reviews|Wide photos with a star summary above the fold. Reviews carry the sale.|#8c2f39|#fbf8f3|#231f20|serif|soft|banner|roomy|framed|landscape
gallery-and-reviews-paper|Paper Gallery and reviews|Wide photos with a star summary above the fold. Reviews carry the sale.|#7a3e1d|#f7f3ea|#2a2118|serif|square|banner|roomy|framed|landscape
gallery-and-reviews-mono|Mono Gallery and reviews|Wide photos with a star summary above the fold. Reviews carry the sale.|#111111|#ffffff|#111111|system|square|banner|roomy|framed|landscape
gallery-and-reviews-slate|Slate Gallery and reviews|Wide photos with a star summary above the fold. Reviews carry the sale.|#2563eb|#f4f5f7|#1c1c1e|system|round|banner|roomy|framed|landscape
gallery-and-reviews-blush|Blush Gallery and reviews|Wide photos with a star summary above the fold. Reviews carry the sale.|#be185d|#fff5f7|#3b0a1e|rounded|round|banner|roomy|framed|landscape
gallery-and-reviews-sage|Sage Gallery and reviews|Wide photos with a star summary above the fold. Reviews carry the sale.|#4d7c0f|#f7f8f2|#1f2a14|rounded|soft|banner|roomy|framed|landscape
gallery-and-reviews-sand|Sand Gallery and reviews|Wide photos with a star summary above the fold. Reviews carry the sale.|#a16207|#faf6ee|#292116|serif|soft|banner|roomy|framed|landscape
gallery-and-reviews-night|Night Gallery and reviews|Wide photos with a star summary above the fold. Reviews carry the sale.|#60a5fa|#0f1115|#e6edf3|system|soft|banner|roomy|framed|landscape
gallery-and-reviews-lagoon|Lagoon Gallery and reviews|Wide photos with a star summary above the fold. Reviews carry the sale.|#0e7490|#f0f9fb|#082f38|rounded|round|banner|roomy|framed|landscape
gallery-and-reviews-graphite|Graphite Gallery and reviews|Wide photos with a star summary above the fold. Reviews carry the sale.|#f59e0b|#1f2328|#f0f3f6|system|soft|banner|roomy|framed|landscape
phone-thumb-grid-ivory|Ivory Phone thumb grid|Two-up on phones with lifted cards and big tap targets. Built for one-handed shopping.|#8c2f39|#fbf8f3|#231f20|serif|soft|plain|compact|elevated|square
phone-thumb-grid-paper|Paper Phone thumb grid|Two-up on phones with lifted cards and big tap targets. Built for one-handed shopping.|#7a3e1d|#f7f3ea|#2a2118|serif|square|plain|compact|elevated|square
phone-thumb-grid-mono|Mono Phone thumb grid|Two-up on phones with lifted cards and big tap targets. Built for one-handed shopping.|#111111|#ffffff|#111111|system|square|plain|compact|elevated|square
phone-thumb-grid-slate|Slate Phone thumb grid|Two-up on phones with lifted cards and big tap targets. Built for one-handed shopping.|#2563eb|#f4f5f7|#1c1c1e|system|round|plain|compact|elevated|square
phone-thumb-grid-blush|Blush Phone thumb grid|Two-up on phones with lifted cards and big tap targets. Built for one-handed shopping.|#be185d|#fff5f7|#3b0a1e|rounded|round|plain|compact|elevated|square
phone-thumb-grid-sage|Sage Phone thumb grid|Two-up on phones with lifted cards and big tap targets. Built for one-handed shopping.|#4d7c0f|#f7f8f2|#1f2a14|rounded|soft|plain|compact|elevated|square
phone-thumb-grid-sand|Sand Phone thumb grid|Two-up on phones with lifted cards and big tap targets. Built for one-handed shopping.|#a16207|#faf6ee|#292116|serif|soft|plain|compact|elevated|square
phone-thumb-grid-night|Night Phone thumb grid|Two-up on phones with lifted cards and big tap targets. Built for one-handed shopping.|#60a5fa|#0f1115|#e6edf3|system|soft|plain|compact|elevated|square
phone-thumb-grid-lagoon|Lagoon Phone thumb grid|Two-up on phones with lifted cards and big tap targets. Built for one-handed shopping.|#0e7490|#f0f9fb|#082f38|rounded|round|plain|compact|elevated|square
phone-thumb-grid-graphite|Graphite Phone thumb grid|Two-up on phones with lifted cards and big tap targets. Built for one-handed shopping.|#f59e0b|#1f2328|#f0f3f6|system|soft|plain|compact|elevated|square
lifestyle-banner-ivory|Ivory Lifestyle banner|A lifestyle banner over a row of lifted cards. Sells the feeling before the product.|#8c2f39|#fbf8f3|#231f20|serif|soft|banner|roomy|elevated|landscape
lifestyle-banner-paper|Paper Lifestyle banner|A lifestyle banner over a row of lifted cards. Sells the feeling before the product.|#7a3e1d|#f7f3ea|#2a2118|serif|square|banner|roomy|elevated|landscape
lifestyle-banner-mono|Mono Lifestyle banner|A lifestyle banner over a row of lifted cards. Sells the feeling before the product.|#111111|#ffffff|#111111|system|square|banner|roomy|elevated|landscape
lifestyle-banner-slate|Slate Lifestyle banner|A lifestyle banner over a row of lifted cards. Sells the feeling before the product.|#2563eb|#f4f5f7|#1c1c1e|system|round|banner|roomy|elevated|landscape
lifestyle-banner-blush|Blush Lifestyle banner|A lifestyle banner over a row of lifted cards. Sells the feeling before the product.|#be185d|#fff5f7|#3b0a1e|rounded|round|banner|roomy|elevated|landscape
lifestyle-banner-sage|Sage Lifestyle banner|A lifestyle banner over a row of lifted cards. Sells the feeling before the product.|#4d7c0f|#f7f8f2|#1f2a14|rounded|soft|banner|roomy|elevated|landscape
lifestyle-banner-sand|Sand Lifestyle banner|A lifestyle banner over a row of lifted cards. Sells the feeling before the product.|#a16207|#faf6ee|#292116|serif|soft|banner|roomy|elevated|landscape
lifestyle-banner-night|Night Lifestyle banner|A lifestyle banner over a row of lifted cards. Sells the feeling before the product.|#60a5fa|#0f1115|#e6edf3|system|soft|banner|roomy|elevated|landscape
lifestyle-banner-lagoon|Lagoon Lifestyle banner|A lifestyle banner over a row of lifted cards. Sells the feeling before the product.|#0e7490|#f0f9fb|#082f38|rounded|round|banner|roomy|elevated|landscape
lifestyle-banner-graphite|Graphite Lifestyle banner|A lifestyle banner over a row of lifted cards. Sells the feeling before the product.|#f59e0b|#1f2328|#f0f3f6|system|soft|banner|roomy|elevated|landscape
bold-drop-ivory|Ivory Bold drop|Limited-release energy: a bold hero, tall product shots and minimal borders.|#8c2f39|#fbf8f3|#231f20|serif|soft|bold|roomy|flat|portrait
bold-drop-paper|Paper Bold drop|Limited-release energy: a bold hero, tall product shots and minimal borders.|#7a3e1d|#f7f3ea|#2a2118|serif|square|bold|roomy|flat|portrait
bold-drop-mono|Mono Bold drop|Limited-release energy: a bold hero, tall product shots and minimal borders.|#111111|#ffffff|#111111|system|square|bold|roomy|flat|portrait
bold-drop-slate|Slate Bold drop|Limited-release energy: a bold hero, tall product shots and minimal borders.|#2563eb|#f4f5f7|#1c1c1e|system|round|bold|roomy|flat|portrait
bold-drop-blush|Blush Bold drop|Limited-release energy: a bold hero, tall product shots and minimal borders.|#be185d|#fff5f7|#3b0a1e|rounded|round|bold|roomy|flat|portrait
bold-drop-sage|Sage Bold drop|Limited-release energy: a bold hero, tall product shots and minimal borders.|#4d7c0f|#f7f8f2|#1f2a14|rounded|soft|bold|roomy|flat|portrait
bold-drop-sand|Sand Bold drop|Limited-release energy: a bold hero, tall product shots and minimal borders.|#a16207|#faf6ee|#292116|serif|soft|bold|roomy|flat|portrait
bold-drop-night|Night Bold drop|Limited-release energy: a bold hero, tall product shots and minimal borders.|#60a5fa|#0f1115|#e6edf3|system|soft|bold|roomy|flat|portrait
bold-drop-lagoon|Lagoon Bold drop|Limited-release energy: a bold hero, tall product shots and minimal borders.|#0e7490|#f0f9fb|#082f38|rounded|round|bold|roomy|flat|portrait
bold-drop-graphite|Graphite Bold drop|Limited-release energy: a bold hero, tall product shots and minimal borders.|#f59e0b|#1f2328|#f0f3f6|system|soft|bold|roomy|flat|portrait
quiet-detail-ivory|Ivory Quiet detail|Slow, careful product pages with framed tall photos. For considered purchases.|#8c2f39|#fbf8f3|#231f20|serif|soft|center|spacious|framed|portrait
quiet-detail-paper|Paper Quiet detail|Slow, careful product pages with framed tall photos. For considered purchases.|#7a3e1d|#f7f3ea|#2a2118|serif|square|center|spacious|framed|portrait
quiet-detail-mono|Mono Quiet detail|Slow, careful product pages with framed tall photos. For considered purchases.|#111111|#ffffff|#111111|system|square|center|spacious|framed|portrait
quiet-detail-slate|Slate Quiet detail|Slow, careful product pages with framed tall photos. For considered purchases.|#2563eb|#f4f5f7|#1c1c1e|system|round|center|spacious|framed|portrait
quiet-detail-blush|Blush Quiet detail|Slow, careful product pages with framed tall photos. For considered purchases.|#be185d|#fff5f7|#3b0a1e|rounded|round|center|spacious|framed|portrait
quiet-detail-sage|Sage Quiet detail|Slow, careful product pages with framed tall photos. For considered purchases.|#4d7c0f|#f7f8f2|#1f2a14|rounded|soft|center|spacious|framed|portrait
quiet-detail-sand|Sand Quiet detail|Slow, careful product pages with framed tall photos. For considered purchases.|#a16207|#faf6ee|#292116|serif|soft|center|spacious|framed|portrait
quiet-detail-night|Night Quiet detail|Slow, careful product pages with framed tall photos. For considered purchases.|#60a5fa|#0f1115|#e6edf3|system|soft|center|spacious|framed|portrait
quiet-detail-lagoon|Lagoon Quiet detail|Slow, careful product pages with framed tall photos. For considered purchases.|#0e7490|#f0f9fb|#082f38|rounded|round|center|spacious|framed|portrait
quiet-detail-graphite|Graphite Quiet detail|Slow, careful product pages with framed tall photos. For considered purchases.|#f59e0b|#1f2328|#f0f3f6|system|soft|center|spacious|framed|portrait
`;

export const LIBRARY: LibraryTheme[] = ROWS.trim().split('\n').map((line, n) => {
  const [key, name, desc, brand_color, background, text, font, corners, hero, density, cards, photo] = line.split('|');
  return {
    key, name, line: desc, kind: 'pattern' as const,
    theme: { brand_color, background, text, font, corners, hero, density, cards, photo } as ShopTheme
  };
});
