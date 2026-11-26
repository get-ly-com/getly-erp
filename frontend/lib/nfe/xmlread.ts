import type { El } from '@/lib/zatca/xml';

// Reads the XML that comes back from SEFAZ and the national NFS-e API, and our own stored files,
// into the same small element tree the builder uses. Enough for well-formed machine XML: elements,
// attributes, text, CDATA, comments and the declaration. Namespace prefixes are dropped from names
// (soap:Body -> Body) because SEFAZ answers mix prefixes freely. Server only.

const ENT: Record<string, string> = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'" };
const decode = (s: string) => s.replace(/&(#x[0-9a-f]+|#\d+|\w+);/gi, (m, e: string) =>
  e[0] === '#' ? String.fromCodePoint(e[1] === 'x' || e[1] === 'X' ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10)) : ENT[e] ?? m);
const local = (n: string) => n.slice(n.indexOf(':') + 1);

export function parseXml(xml: string): El {
  const root: El = { name: '#root', children: [] };
  const stack: El[] = [root];
  const re = /<!\[CDATA\[([\s\S]*?)\]\]>|<!--[\s\S]*?-->|<\?[\s\S]*?\?>|<!DOCTYPE[^>]*>|<\/([^\s>]+)\s*>|<([^\s/>]+)((?:\s+[^\s=]+\s*=\s*(?:"[^"]*"|'[^']*'))*)\s*(\/?)>|([^<]+)/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(xml))) {
    const top = stack[stack.length - 1];
    if (m[1] !== undefined) top.children!.push(m[1]);
    else if (m[2]) { if (stack.length > 1) stack.pop(); }
    else if (m[3]) {
      const attrs: Record<string, string> = {};
      const ar = /([^\s=]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/g;
      let a: RegExpExecArray | null;
      while ((a = ar.exec(m[4] || ''))) attrs[a[1]] = decode(a[2] ?? a[3] ?? '');
      const node: El = { name: local(m[3]), attrs, children: [] };
      top.children!.push(node);
      if (!m[5]) stack.push(node);
    } else if (m[6] !== undefined && m[6].trim()) top.children!.push(decode(m[6]));
  }
  const first = root.children!.find((c) => typeof c !== 'string') as El | undefined;
  if (!first) throw new Error('Not XML');
  return first;
}

export function find(e: El | null | undefined, path: string): El | null {
  if (!e) return null;
  const [head, ...rest] = path.split('/');
  const walk = (n: El): El | null => {
    for (const c of n.children || []) if (typeof c !== 'string') { if (c.name === head) return c; const f = walk(c); if (f) return f; }
    return null;
  };
  const hit = e.name === head ? e : walk(e);
  return hit && rest.length ? find(hit, rest.join('/')) : hit;
}

export function findAll(e: El | null | undefined, name: string): El[] {
  const out: El[] = [];
  const walk = (n: El) => { for (const c of n.children || []) if (typeof c !== 'string') { if (c.name === name) out.push(c); else walk(c); } };
  if (e) walk(e);
  return out;
}

export const text = (e: El | null | undefined): string => (e?.children || []).map((c) => (typeof c === 'string' ? c : text(c))).join('');
export const val = (e: El | null | undefined, path: string): string => text(find(e, path)).trim();

// The raw text of the first <name ...>...</name> element, exactly as written (for the protocol and signed parts)
export function rawElement(xml: string, name: string): string | null {
  const re = new RegExp(`<(?:[A-Za-z0-9_]+:)?${name}[\\s>][\\s\\S]*?</(?:[A-Za-z0-9_]+:)?${name}>`);
  const m = xml.match(re);
  return m ? m[0] : null;
}
