// Shop search: forgives typos and plurals, and ranks the best matches first. No imports, so it is tested on its own
// (tests/shopSearch.test.mts). The shop's own synonyms (Shop > Search) are expanded by the caller before matching.

export type Searchable = { name: string; description?: string; sku?: string; variants?: { title: string }[] | null };

const fold = (s: string) => s.toLowerCase().normalize('NFKD').replace(/[̀-ͯ]/g, '');
const wordsOf = (s: string) => fold(s).split(/[^\p{L}\p{N}]+/u).filter(Boolean);
const stem = (w: string) => (w.length > 4 && w.endsWith('ies') ? `${w.slice(0, -3)}y` : w.length > 3 && /[^s]s$/.test(w) ? w.slice(0, -1) : w);

// Edit distance, stopping early once it is past the limit
function within(a: string, b: string, max: number): boolean {
  if (Math.abs(a.length - b.length) > max) return false;
  let prev = Array.from({ length: b.length + 1 }, (_, i) => i);
  for (let i = 1; i <= a.length; i++) {
    const cur = [i];
    let best = i;
    for (let j = 1; j <= b.length; j++) {
      const v = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
      cur.push(v);
      if (v < best) best = v;
    }
    if (best > max) return false;
    prev = cur;
  }
  return prev[b.length] <= max;
}

const allowed = (term: string) => (term.length >= 8 ? 2 : term.length >= 4 ? 1 : 0);

// How well one search word matches a list of words: 3 exact or starts-with, 2 inside a word, 1 close spelling, 0 none
function wordScore(term: string, words: string[]): number {
  const t = stem(term);
  let best = 0;
  for (const raw of words) {
    const w = stem(raw);
    if (w === t || w.startsWith(t)) return 3;
    if (t.length >= 3 && w.includes(t)) best = Math.max(best, 2);
    else if (best < 1 && allowed(t) && (within(t, w, allowed(t)) || (w.length > t.length && within(t, w.slice(0, t.length), allowed(t))))) best = 1;
  }
  return best;
}

// Score of a product for the search: 0 means leave it out. Every search word must match (or one of its synonyms).
export function searchScore(p: Searchable, termGroups: string[][]): number {
  if (!termGroups.length) return 1;
  const name = wordsOf(p.name);
  const rest = wordsOf(`${p.description || ''} ${p.sku || ''} ${(p.variants || []).map((v) => v.title).join(' ')}`);
  let total = 0;
  for (const group of termGroups) {
    let best = 0;
    for (const term of group) {
      for (const t of wordsOf(term)) {
        best = Math.max(best, wordScore(t, name) * 2, wordScore(t, rest));
      }
    }
    if (best === 0) return 0;
    total += best;
  }
  return total;
}
