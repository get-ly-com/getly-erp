// Gives each of the 100 demo shops its own theme: 100 shops, 100 themes, each used once (Hungarian algorithm).
// Cost: 0 = the kit's own theme, 1 = same layout in another palette, 3 = a layout that suits the industry group,
// 9 = anything else. Output: theme-map.json { kitKey: themeKey }.
import { readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const here = dirname(fileURLToPath(import.meta.url));
const kits = JSON.parse(readFileSync(join(here, '..', '..', 'lib', 'shopKits.ts'), 'utf8').split('SHOP_KITS: ShopKit[] = ')[1].trim().replace(/;$/, ''));
const themes = readFileSync(join(here, '..', '..', 'lib', 'shopThemes.ts'), 'utf8').split('`')[1].trim().split('\n').map((r) => r.split('|')[0]);
const layoutOf = (t) => t.split('-').slice(0, 2).join('-');
const SUITS = {
  Fashion: ['editorial-drawer', 'high-street', 'luxury-quiet', 'gallery-scroll', 'floating-panel', 'lookbook-tiles', 'drop-dark', 'swatch-grid'],
  Beauty: ['luxury-quiet', 'swatch-grid', 'gift-soft', 'pastel-pop', 'bold-block', 'gallery-scroll'],
  'Food and drink': ['grocery-quick', 'menu-rows', 'market-editorial', 'deal-rows', 'zine-mono', 'marketplace-dense'],
  Health: ['grocery-quick', 'bold-block', 'marketplace-dense', 'tech-showcase', 'deal-rows'],
  Home: ['gallery-scroll', 'gift-soft', 'editorial-drawer', 'collectible-spec', 'print-studio', 'luxury-quiet', 'lookbook-tiles', 'market-editorial'],
  Kids: ['pastel-pop', 'print-studio', 'gift-soft', 'grocery-quick'],
  Electronics: ['tech-showcase', 'marketplace-dense', 'deal-rows', 'drop-dark', 'collectible-spec', 'high-street'],
  Hobbies: ['collectible-spec', 'tech-showcase', 'zine-mono', 'drop-dark', 'floating-panel', 'print-studio', 'high-street'],
  Pets: ['grocery-quick', 'pastel-pop', 'bold-block'],
  Auto: ['tech-showcase', 'deal-rows', 'marketplace-dense', 'drop-dark'],
  Business: ['marketplace-dense', 'deal-rows', 'tech-showcase', 'bold-block', 'collectible-spec', 'print-studio', 'high-street'],
  Digital: ['print-studio', 'zine-mono', 'drop-dark', 'collectible-spec']
};
const cost = kits.map((k) => themes.map((t) => (t === k.theme ? 0 : layoutOf(t) === layoutOf(k.theme) ? 1 : (SUITS[k.group] || []).includes(layoutOf(t)) ? 3 : 9)));

// Hungarian algorithm (square matrix), returns column for each row
function hungarian(a) {
  const n = a.length; const u = Array(n + 1).fill(0), v = Array(n + 1).fill(0), p = Array(n + 1).fill(0), way = Array(n + 1).fill(0);
  for (let i = 1; i <= n; i++) {
    p[0] = i; let j0 = 0; const minv = Array(n + 1).fill(Infinity); const used = Array(n + 1).fill(false);
    do {
      used[j0] = true; const i0 = p[j0]; let delta = Infinity, j1 = 0;
      for (let j = 1; j <= n; j++) if (!used[j]) {
        const cur = a[i0 - 1][j - 1] - u[i0] - v[j];
        if (cur < minv[j]) { minv[j] = cur; way[j] = j0; }
        if (minv[j] < delta) { delta = minv[j]; j1 = j; }
      }
      for (let j = 0; j <= n; j++) { if (used[j]) { u[p[j]] += delta; v[j] -= delta; } else minv[j] -= delta; }
      j0 = j1;
    } while (p[j0] !== 0);
    do { const j1 = way[j0]; p[j0] = p[j1]; j0 = j1; } while (j0);
  }
  const row = Array(n); for (let j = 1; j <= n; j++) row[p[j] - 1] = j - 1; return row;
}
const pick = hungarian(cost);
const map = Object.fromEntries(kits.map((k, i) => [k.key, themes[pick[i]]]));
const tally = { kept: 0, samelayout: 0, suits: 0, other: 0 };
kits.forEach((k, i) => { const c = cost[i][pick[i]]; tally[c === 0 ? 'kept' : c === 1 ? 'samelayout' : c === 3 ? 'suits' : 'other']++; });
if (new Set(Object.values(map)).size !== 100) throw new Error('themes not unique');
writeFileSync(join(here, 'theme-map.json'), JSON.stringify(map, null, 1));
console.log('100 shops, 100 different themes:', JSON.stringify(tally));
kits.forEach((k, i) => { if (cost[i][pick[i]] >= 9) console.log('  poor fit:', k.key, '->', map[k.key]); });
