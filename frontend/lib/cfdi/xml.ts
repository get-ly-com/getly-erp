// A small XML writer for CFDI. Attributes keep the order given (SAT does not require an order in the
// XML, but a stable one keeps documents readable and diffable). Values are escaped for XML; the
// cadena original is built from the same values (see build.ts), never by re-reading this text.

export type Attrs = [string, string | number | null | undefined][];
export type Node = { name: string; attrs: Attrs; children: Node[] };

export const node = (name: string, attrs: Attrs, ...children: (Node | null | undefined | false)[]): Node => ({
  name, attrs, children: children.filter((c): c is Node => !!c)
});

const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')
  .replace(/\t/g, '&#x9;').replace(/\n/g, '&#xA;').replace(/\r/g, '&#xD;');

export function serialize(n: Node): string {
  const a = n.attrs.filter(([, v]) => v !== null && v !== undefined && v !== '').map(([k, v]) => ` ${k}="${esc(String(v))}"`).join('');
  if (!n.children.length) return `<${n.name}${a}/>`;
  return `<${n.name}${a}>${n.children.map(serialize).join('')}</${n.name}>`;
}

export const xmlDoc = (root: Node) => `<?xml version="1.0" encoding="UTF-8"?>${serialize(root)}`;
