import type { ShopTheme } from '@/lib/shopTheme';

// The theme library: 100 ready-made looks for the online shop.
//  * 50 store patterns: the layouts the best-selling online shops use (dense marketplace grid, minimal luxury,
//    editorial, bold drop, and so on). Generic patterns only: no brand's name, logo or trade dress.
//  * 50 originals built around the shopper: contrast, scanning, thumb reach, calm, colour-blind safety.
// Every theme passes WCAG contrast: text 4.5:1 on the background, buttons 3:1 (checked by scripts in review).

export type LibraryTheme = { key: string; name: string; line: string; kind: 'pattern' | 'original'; theme: ShopTheme };

// key | name | line | brand | background | text | font | corners | hero | density | cards | photo
const ROWS = `
market-dense|Marketplace dense|Five-up grid, square photos and flat cards for a big catalogue|#c2410c|#f6f7f8|#111418|system|square|plain|compact|flat|square
daily-deals|Daily deals|A loud banner over a compact grid, made for promotions|#be185d|#ffffff|#16181d|system|soft|bold|compact|framed|square
minimal-luxe|Minimal luxury|White space, serif type and tall photos|#1a1a1a|#ffffff|#1a1a1a|serif|square|center|spacious|flat|portrait
editorial|Editorial|A magazine feel with serif headlines and big photos|#8c2f39|#fbf8f3|#231f20|serif|square|plain|spacious|flat|portrait
drop-bold|Limited drop|Black and white with a shouting banner|#e5ff00|#0b0b0b|#f5f5f5|system|square|bold|roomy|flat|portrait
tech-clean|Tech clean|Bright and airy, every product on white|#2563eb|#f4f5f7|#1c1c1e|system|round|center|spacious|elevated|square
dtc-soft|Direct-to-consumer|Warm neutrals and rounded, lifted cards|#c2410c|#faf6f1|#2b2420|rounded|round|banner|roomy|elevated|square
blush|Blush|Soft pink, serif names and tall photos|#be185d|#fff5f7|#3b0a1e|serif|round|banner|roomy|flat|portrait
fresh-market|Fresh market|Green and friendly with a quick-pick grid|#15803d|#f7fbf7|#14291b|rounded|soft|banner|compact|framed|square
outdoor|Outdoor|Earthy colours and wide landscape photos|#b45309|#f5f3ee|#1f2a1f|system|soft|bold|roomy|framed|landscape
playful|Playful|Bright purple, round corners, bouncy cards|#7c3aed|#fffaf0|#2a1f3d|rounded|round|bold|roomy|elevated|square
living|Home and living|Calm beige, centred welcome, wide photos|#9a6b4f|#f8f5f0|#2d2620|serif|soft|center|spacious|flat|landscape
bookshop|Bookshop|Cream paper and deep red, cover-shaped photos|#7f1d1d|#fdfaf3|#1f1a14|serif|square|plain|roomy|framed|portrait
fine-gold|Fine gold|Gold on near-black, lots of room to breathe|#c9a227|#0f0f10|#f4efe6|serif|square|center|spacious|flat|square
performance|Performance|Red and black, square and fast|#dc2626|#ffffff|#0a0a0a|system|square|bold|roomy|flat|square
roaster|Roaster|Coffee browns on warm paper|#7a3e1d|#f7f3ea|#2a2118|serif|soft|banner|roomy|framed|square
pet-friendly|Pet friendly|Teal and round, an easy compact grid|#0d9488|#f4fbfa|#12302c|rounded|round|banner|compact|elevated|square
circuit|Circuit|Cyan on dark for gadgets and gear|#22d3ee|#0b0f14|#e6edf3|system|soft|bold|compact|framed|square
mono-fashion|Mono fashion|Pure black and white, tall photos|#111111|#ffffff|#111111|system|square|plain|roomy|flat|portrait
handmade|Handmade|Cream, amber and rounded frames|#b45309|#fbf7ef|#3a2a1a|serif|round|banner|roomy|framed|square
wellness|Wellness|Leaf green, centred and quiet|#4d7c0f|#f7f8f2|#1f2a14|rounded|round|center|spacious|flat|portrait
cellar|Cellar|Deep wine on dark, serif labels|#e0607e|#140b0e|#f3e9ec|serif|square|bold|roomy|flat|portrait
showroom|Showroom|Grey and graphite, wide room photos|#3f3f46|#f4f4f2|#18181b|system|square|plain|spacious|flat|landscape
desk|Desk|Typewriter type and a tidy grid|#2563eb|#fffdf7|#1e293b|mono|soft|banner|compact|framed|square
florist|Florist|Pink and soft with tall bouquets|#db2777|#fffbfc|#3f1d2b|serif|round|center|roomy|elevated|portrait
parts|Parts catalogue|Orange accents, dense list-like grid|#ea580c|#f3f4f6|#111827|system|square|plain|compact|framed|square
arcade|Arcade|Purple glow on dark, wide shots|#a855f7|#0d0a14|#ece8f5|system|soft|bold|compact|elevated|landscape
bakery|Bakery|Warm orange, round and lifted|#c2410c|#fff8ef|#3b2414|rounded|round|banner|roomy|elevated|square
clinical|Clinical|Clean white with a teal accent|#0f766e|#ffffff|#0f172a|system|round|center|spacious|flat|portrait
box-club|Box club|Bold rose banner and round cards|#e11d48|#fff7ed|#1c1917|rounded|round|bold|roomy|elevated|square
gallery|Gallery|Off-white walls for art and prints|#18181b|#fafaf9|#18181b|serif|square|center|spacious|flat|portrait
optician|Optician|Cool blue, wide lifted cards|#0369a1|#f8fafc|#0f172a|system|round|plain|roomy|elevated|landscape
sneaker-wall|Sneaker wall|Orange pops on a compact wall of products|#ea580c|#f5f5f4|#0c0a09|system|soft|bold|compact|elevated|square
tea-house|Tea house|Olive green on rice paper|#3f6212|#f6f5ec|#1c2410|serif|soft|banner|roomy|flat|square
nursery|Nursery|Gentle sky blue and round corners|#0284c7|#f5fbff|#0c2a3e|rounded|round|banner|roomy|elevated|square
hardware|Hardware|Yellow-brown on white, built for many items|#a16207|#fafaf9|#1c1917|system|square|plain|compact|framed|square
timepiece|Timepiece|Brass on black, centred and spacious|#c9a46b|#111111|#f2f0ea|serif|square|center|spacious|flat|square
summer|Summer|Sea blue, bold banner, tall photos|#0e7490|#f0fbfd|#083344|rounded|round|bold|roomy|flat|portrait
vintage|Vintage|Faded paper and rust, typewriter type|#9a3412|#f3ead8|#2b1d10|mono|square|banner|roomy|framed|portrait
care|Health and care|Green cross colours, quick compact grid|#15803d|#ffffff|#0f172a|system|soft|plain|compact|framed|square
vinyl|Vinyl|Yellow on black, square sleeves|#facc15|#121212|#f4f4f5|mono|square|bold|roomy|flat|square
scent|Scent|Amber and stone, centred and calm|#92400e|#faf7f2|#292524|serif|round|center|roomy|flat|portrait
ride|Ride|Emerald accents and wide action shots|#047857|#f9fafb|#111827|system|soft|bold|roomy|framed|landscape
silk|Silk|Deep rose, serif and spacious|#9f1239|#fff5f5|#2a0a12|serif|soft|center|spacious|flat|portrait
toy-box|Toy box|Sunny, round and compact|#b45309|#fffbeb|#1f2937|rounded|round|bold|compact|elevated|square
kitchen|Kitchen|Tomato red on white, framed cards|#b91c1c|#fafaf9|#1c1917|system|soft|banner|roomy|framed|square
night-trail|Night trail|Lime on deep green-black|#84cc16|#0f1410|#e8efe6|system|soft|bold|roomy|framed|landscape
trade-counter|Trade counter|Business blue, dense and practical|#1d4ed8|#f8fafc|#0f172a|system|square|plain|compact|framed|square
gift-wrap|Gift wrap|Magenta and lilac, round and lifted|#a21caf|#fdf7ff|#2e1065|rounded|round|banner|roomy|elevated|square
dark-luxe|Dark luxe|Gold on black, serif and tall photos|#d4af37|#0a0a0a|#f5f0e6|serif|square|center|spacious|flat|portrait
high-contrast|High contrast|Black on white, over 15:1 text, framed cards|#000000|#ffffff|#000000|system|soft|plain|roomy|framed|square
easy-read|Easy read|Roomy cards and wide photos for unhurried shoppers|#1d4ed8|#ffffff|#111827|system|soft|plain|spacious|framed|landscape
thumb-first|Thumb first|Two-up phone grid with big, round buttons|#c2410c|#ffffff|#111827|rounded|round|plain|compact|elevated|square
quick-scan|Quick scan|Flat, dense grid to compare at a glance|#0f766e|#f8fafc|#0f172a|system|square|plain|compact|flat|square
calm|Calm|Muted slate, nothing shouts|#475569|#f8fafc|#1e293b|rounded|round|center|roomy|flat|landscape
colour-safe|Colour-blind safe|Blue and orange only, never red against green|#0057b8|#ffffff|#14171a|system|soft|banner|roomy|framed|square
night-comfort|Night comfort|Soft dark mode that is easy on tired eyes|#7dd3fc|#15181d|#e5e7eb|system|soft|plain|roomy|framed|square
sunlight|Sunlight|Strong contrast for phones used outdoors|#b91c1c|#ffffff|#0a0a0a|system|square|bold|roomy|framed|square
focus|Focus|One clear call to action, no clutter|#2563eb|#ffffff|#111827|system|round|center|spacious|flat|square
trust|Trust first|Steady blues and framed cards that feel safe|#1e40af|#f8fafc|#0f172a|system|soft|banner|roomy|framed|square
warm-welcome|Warm welcome|Friendly orange and lifted round cards|#c2410c|#fffaf5|#292524|rounded|round|banner|roomy|elevated|square
photo-first|Photo first|Tall photos and almost no chrome|#111827|#ffffff|#111827|system|square|plain|roomy|flat|portrait
side-by-side|Side by side|Wide photos in a compact grid for comparing|#0369a1|#ffffff|#0f172a|system|soft|plain|compact|framed|landscape
midnight|Midnight|Lavender on deep night, tall photos|#a78bfa|#121019|#ece9f6|rounded|round|center|roomy|elevated|portrait
paper|Paper|Warm paper and ink-brown buttons|#7a3e1d|#f7f3ea|#2a2118|serif|soft|plain|roomy|framed|square
mint|Mint|Cool mint, round and fresh|#047857|#f0fdf7|#052e1f|rounded|round|banner|roomy|flat|square
citrus|Citrus|Orange zest and a bold welcome|#c2410c|#fffbea|#292014|rounded|round|bold|roomy|elevated|square
ocean|Ocean|Deep teal and wide horizons|#0e7490|#f0f9fb|#082f38|system|round|banner|roomy|elevated|landscape
slate|Slate|Cool grey, square and orderly|#334155|#f1f5f9|#0f172a|system|square|plain|roomy|framed|square
sand|Sand|Golden sand and serif names|#a16207|#faf6ee|#292116|serif|soft|center|roomy|flat|square
berry|Berry|Berry red, bold and rounded|#9d174d|#fff7fa|#2a0f1c|rounded|round|bold|roomy|elevated|square
forest|Forest|Pine green and wide photos|#166534|#f4f7f2|#14261a|serif|soft|banner|roomy|framed|landscape
graphite|Graphite|Amber on charcoal, compact grid|#f59e0b|#1f2328|#f0f3f6|system|soft|plain|compact|framed|square
lilac|Lilac|Soft violet, centred and tall|#6d28d9|#faf7ff|#1e1236|rounded|round|center|roomy|flat|portrait
terracotta|Terracotta|Fired clay and round lifted cards|#b4532a|#fbf4ee|#2b1a12|serif|round|banner|roomy|elevated|square
ink|Ink|Navy ink on cream, serif and spacious|#1e3a8a|#fdfdfb|#0b1020|serif|square|plain|spacious|flat|portrait
neon|Neon|Pink neon on black, typewriter type|#f472b6|#0c0a12|#f4eefa|mono|square|bold|compact|framed|square
cloud|Cloud|Light blue-grey and soft lifted cards|#2563eb|#f7f9fc|#1a2233|rounded|round|plain|roomy|elevated|square
clay|Clay|Earthy red-brown, centred, wide photos|#9a3412|#f5efe9|#2b211b|rounded|soft|center|roomy|flat|landscape
noir|Noir|White on black, tall and stark|#ffffff|#000000|#ffffff|system|square|plain|roomy|flat|portrait
lemon|Lemon|Sunny yellow and bold round shapes|#a16207|#fffde8|#1f1a05|rounded|round|bold|roomy|elevated|square
steel|Steel|Engineered blue, mono type, dense|#0f62fe|#f4f4f4|#161616|mono|square|plain|compact|framed|square
rose|Rose|Rose red on blush, serif and tall|#e11d48|#fff1f2|#3f0a17|serif|round|banner|roomy|flat|portrait
jade|Jade|Jade green, centred and spacious|#0f766e|#ecfdf8|#042f2a|system|soft|center|spacious|flat|square
cocoa|Cocoa|Caramel on dark chocolate|#d6a36b|#1f1612|#f3e9df|serif|soft|bold|roomy|flat|square
arctic|Arctic|Ice blue on white, lifted and wide|#0284c7|#ffffff|#0c1a26|system|round|center|spacious|elevated|landscape
sunset|Sunset|Orange glow and tall round cards|#c2410c|#fff7f0|#2a160a|rounded|round|bold|roomy|elevated|portrait
olive|Olive|Olive and cream, serif, framed|#4d7c0f|#f7f7ef|#1e2410|serif|square|plain|roomy|framed|portrait
cobalt|Cobalt|Electric blue and a compact grid|#1d4ed8|#eef2ff|#0b1437|system|soft|bold|compact|elevated|square
pearl|Pearl|Stone grey, serif, spacious and tall|#57534e|#fafaf9|#1c1917|serif|round|center|spacious|flat|portrait
plum|Plum|Orchid on deep plum, serif|#c084fc|#160f1d|#f2eaf8|serif|soft|center|roomy|flat|portrait
coral|Coral|Coral buttons and a quick compact grid|#c2410c|#fff8f6|#2a1410|rounded|round|banner|compact|elevated|square
moss|Moss|Moss green and typewriter type|#3f6212|#f3f5ec|#1a2410|mono|soft|plain|roomy|framed|square
sky|Sky|Clear sky blue and wide photos|#0369a1|#f0f8ff|#0b2239|rounded|round|banner|roomy|flat|landscape
charcoal|Charcoal|Amber on charcoal, bold and dense|#fbbf24|#2a2a2e|#f4f4f5|system|square|bold|compact|flat|square
blossom|Blossom|Cherry blossom pink, round and lifted|#be185d|#fdf2f8|#3b0a24|rounded|round|center|roomy|elevated|square
denim|Denim|Indigo blue, framed and tall|#1e40af|#f3f6fb|#111a33|system|soft|plain|roomy|framed|portrait
saffron|Saffron|Spice gold and a bold serif welcome|#b45309|#fffaf0|#27190a|serif|soft|bold|roomy|framed|square
glacier|Glacier|Glacial teal, mono type, spacious|#0e7490|#f5fbfc|#0b2a33|mono|square|center|spacious|flat|landscape
aurora|Aurora|Teal glow on dark, round and wide|#2dd4bf|#0b1416|#e3f2f1|rounded|round|bold|roomy|elevated|landscape
`;

export const LIBRARY: LibraryTheme[] = ROWS.trim().split('\n').map((line, n) => {
  const [key, name, desc, brand_color, background, text, font, corners, hero, density, cards, photo] = line.split('|');
  return {
    key, name, line: desc, kind: n < 50 ? 'pattern' : 'original',
    theme: { brand_color, background, text, font, corners, hero, density, cards, photo } as ShopTheme
  };
});
