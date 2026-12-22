// Reads the items of an RSS or Atom feed. Pure, no imports.
export type FeedItem = { guid: string; title: string; link: string };

const MAX_ITEMS = 100;
const codePoint = (n: number) => (n > 0 && n <= 0x10ffff ? String.fromCodePoint(n) : '');
const entities = (s: string) => s
  .replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&nbsp;/g, ' ')
  .replace(/&#x([0-9a-f]{1,6});/gi, (_, n) => codePoint(parseInt(n, 16))).replace(/&#(\d{1,7});/g, (_, n) => codePoint(Number(n))).replace(/&amp;/g, '&');

const field = (block: string, name: string) => {
  const raw = block.match(new RegExp(`<${name}(?:\\s[^>]*)?>([\\s\\S]*?)</${name}>`, 'i'))?.[1] ?? '';
  const cdata = raw.match(/^\s*<!\[CDATA\[([\s\S]*?)\]\]>\s*$/);
  return cdata ? cdata[1].trim() : entities(raw).trim();
};
const attribute = (tag: string, name: string) => entities(tag.match(new RegExp(`\\s${name}\\s*=\\s*["']([^"']*)["']`, 'i'))?.[1] ?? '');

// Atom keeps the address in an attribute, and can list several: the page itself has rel="alternate" or none
const atomLink = (block: string) => {
  const links = block.match(/<link\s[^>]*>/gi) || [];
  const page = links.find((l) => ['', 'alternate'].includes(attribute(l, 'rel')) && attribute(l, 'href'));
  return page ? attribute(page, 'href') : '';
};

// Titles may hold escaped markup and entities escaped twice
const words = (s: string) => entities(s.replace(/<[^>]+>/g, ' ')).replace(/\s+/g, ' ').trim().slice(0, 300);

export function isFeed(xml: string) { return /<(rss|feed|rdf:RDF)[\s>]/i.test(xml.slice(0, 5000)); }

export function readFeed(xml: string, base: string): FeedItem[] {
  const blocks = xml.match(/<(item|entry)[\s>][\s\S]*?<\/\1>/gi) || [];
  return blocks.slice(0, MAX_ITEMS).flatMap((block) => {
    let link = field(block, 'link') || atomLink(block);
    try { link = new URL(link, base).toString(); } catch { return []; }
    const title = words(field(block, 'title'));
    if (!title || !/^https?:/.test(link)) return [];
    return [{ guid: (field(block, 'guid') || field(block, 'id') || link).slice(0, 500), title, link }];
  });
}
