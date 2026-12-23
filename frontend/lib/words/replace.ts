// "Call customers patients": the same change made in every phrase that uses the word.
const escape = (text: string) => text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

const likeCase = (model: string, text: string) => {
  if (model.length > 1 && model === model.toUpperCase() && model !== model.toLowerCase()) return text.toUpperCase();
  if (model[0] !== model[0].toLowerCase()) return text[0].toUpperCase() + text.slice(1);
  return text;
};

export type WordPair = { from: string; to: string; fromMany?: string; toMany?: string };

/** The phrase with the word changed, or null when it doesn't use the word. Keeps capitals, plurals, and a or an. */
export function replaceWord(phrase: string, { from, to, fromMany, toMany }: WordPair): string | null {
  const pairs = [
    [fromMany, toMany],
    [from, to],
  ]
    .map((pair) => pair.map((text) => (text || '').trim()))
    .filter(([a, b]) => a && b);
  if (!pairs.length) return null;
  // "Customer" to "Patient" was typed with capitals out of habit: inside a sentence it's "your patients". CEO or iPhone stay as typed.
  const plain = (a: string, b: string) =>
    a[0] !== a[0].toLowerCase() && b.slice(1) === b.slice(1).toLowerCase() ? b[0].toLowerCase() + b.slice(1) : b;
  const known = new Map(pairs.map(([a, b]) => [a.toLowerCase(), plain(a, b)]));
  // Longest first, so "customers" isn't read as "customer" and an s
  const words = [...known.keys()]
    .sort((a, b) => b.length - a.length)
    .map(escape)
    .join('|');
  const find = new RegExp(`(?<![\\p{L}\\p{N}_])(?:(an?)(\\s+))?(${words})(?![\\p{L}\\p{N}_])`, 'giu');
  let hit = false;
  const out = phrase.replace(find, (_all, article: string | undefined, space: string | undefined, word: string) => {
    hit = true;
    const next = likeCase(word, known.get(word.toLowerCase())!);
    if (!article) return next;
    return `${likeCase(article.length > 1 ? article[0] : article, /^[aeiou]/i.test(next) ? 'an' : 'a')}${space}${next}`;
  });
  return hit && out !== phrase ? out : null;
}
