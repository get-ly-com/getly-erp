// Browser only. Turns files into knowledge base pages for the import screen (KbImport.tsx).
// Word .docx (headings, bold, italic, underline, lists, tables, links), Markdown, HTML, plain text,
// a Notion export (.zip of Markdown or HTML pages, page tree kept) and a Confluence space HTML export (.zip).
// Nothing here saves: it only returns a list of pages. Every body still goes through cleanHtml before saving.

export type ImportPage = { key: string; title: string; html: string; parent: string | null; source: string };

export const MAX_IMPORT_BYTES = 50 * 1024 * 1024;
export const MAX_PAGES = 500;
export const MAX_BODY = 400_000;
export const IMPORT_ACCEPT = '.docx,.md,.markdown,.html,.htm,.txt,.zip';

const ext = (name: string) => (name.includes('.') ? name.split('.').pop()!.toLowerCase() : '');
const baseName = (path: string) => path.split('/').pop() || path;
const stripExt = (name: string) => name.replace(/\.[^./]+$/, '');
const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

// Notion adds a 32-character id to every file and folder name: "Returns policy 3f2a…e9.md"
const NOTION_ID = /\s+[0-9a-f]{32}$/i;
const titleFromName = (name: string) => stripExt(baseName(name)).replace(NOTION_ID, '').replace(/[_-]+/g, ' ').trim() || 'Untitled';

// ---------- plain text ----------

export function textToHtml(text: string): string {
  return text.replace(/\r\n?/g, '\n').split(/\n{2,}/).map((block) => block.trim()).filter(Boolean)
    .map((block) => `<p>${esc(block).replace(/\n/g, '<br>')}</p>`).join('');
}

// ---------- Markdown (the common subset: headings, emphasis, code, lists, quotes, tables, links, rules) ----------

function inlineMd(text: string): string {
  const codes: string[] = [];
  let s = text.replace(/`([^`]+)`/g, (_, c) => { codes.push(`<code>${esc(c)}</code>`); return `\u0000${codes.length - 1}\u0000`; });
  s = esc(s)
    .replace(/!\[([^\]]*)\]\([^)]*\)/g, '$1')
    .replace(/\[([^\]]+)\]\(([^)\s]+)(?:\s+&quot;[^&]*&quot;)?\)/g, (_, label, href) => `<a href="${href}">${label}</a>`)
    .replace(/\*\*([^*]+)\*\*|__([^_]+)__/g, (_, a, b) => `<strong>${a || b}</strong>`)
    .replace(/(^|[^*])\*([^*\s][^*]*)\*/g, '$1<em>$2</em>')
    .replace(/(^|[^\w_])_([^_\s][^_]*)_(?!\w)/g, '$1<em>$2</em>')
    .replace(/~~([^~]+)~~/g, '<s>$1</s>');
  return s.replace(/\u0000(\d+)\u0000/g, (_, n) => codes[Number(n)]);
}

const tableCells = (line: string) => line.trim().replace(/^\||\|$/g, '').split('|').map((c) => c.trim());

export function markdownToHtml(md: string): string {
  const lines = md.replace(/\r\n?/g, '\n').split('\n');
  const out: string[] = [];
  let i = 0;
  const heading = (level: number) => `h${Math.min(Math.max(level + 1, 2), 4)}`;
  while (i < lines.length) {
    const line = lines[i];
    if (!line.trim()) { i += 1; continue; }
    const fence = line.match(/^\s*(```|~~~)/);
    if (fence) {
      const code: string[] = [];
      i += 1;
      while (i < lines.length && !lines[i].trim().startsWith(fence[1])) { code.push(lines[i]); i += 1; }
      i += 1;
      out.push(`<pre><code>${esc(code.join('\n'))}</code></pre>`);
      continue;
    }
    const h = line.match(/^(#{1,6})\s+(.*?)\s*#*\s*$/);
    if (h) { const tag = heading(h[1].length); out.push(`<${tag}>${inlineMd(h[2])}</${tag}>`); i += 1; continue; }
    if (/^\s*([-*_])(\s*\1){2,}\s*$/.test(line)) { out.push('<hr>'); i += 1; continue; }
    if (line.includes('|') && i + 1 < lines.length && /^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$/.test(lines[i + 1])) {
      const head = tableCells(line);
      const rows: string[][] = [];
      i += 2;
      while (i < lines.length && lines[i].includes('|') && lines[i].trim()) { rows.push(tableCells(lines[i])); i += 1; }
      out.push(`<table><thead><tr>${head.map((c) => `<th>${inlineMd(c)}</th>`).join('')}</tr></thead><tbody>${
        rows.map((r) => `<tr>${head.map((_, n) => `<td>${inlineMd(r[n] || '')}</td>`).join('')}</tr>`).join('')}</tbody></table>`);
      continue;
    }
    if (/^\s*>/.test(line)) {
      const quote: string[] = [];
      while (i < lines.length && /^\s*>/.test(lines[i])) { quote.push(lines[i].replace(/^\s*>\s?/, '')); i += 1; }
      out.push(`<blockquote>${markdownToHtml(quote.join('\n'))}</blockquote>`);
      continue;
    }
    const item = /^(\s*)([-*+]|\d+[.)])\s+(.*)$/;
    if (item.test(line)) {
      out.push(listMd(lines, i, (next) => { i = next; }));
      continue;
    }
    const para: string[] = [];
    while (i < lines.length && lines[i].trim() && !/^(#{1,6}\s|\s*>|\s*```|\s*~~~)/.test(lines[i]) && !item.test(lines[i])) { para.push(lines[i].trim()); i += 1; }
    out.push(`<p>${para.map(inlineMd).join('<br>')}</p>`);
  }
  return out.join('');
}

// Nested lists by indent; "- [ ]" task items become ☐ / ☑ like the app's own checklists
function listMd(lines: string[], start: number, done: (next: number) => void): string {
  const item = /^(\s*)([-*+]|\d+[.)])\s+(.*)$/;
  const first = lines[start].match(item)!;
  const indent = first[1].length;
  const tag = /\d/.test(first[2]) ? 'ol' : 'ul';
  const parts: string[] = [];
  let i = start;
  while (i < lines.length) {
    const m = lines[i].match(item);
    if (!m || m[1].length < indent) break;
    if (m[1].length === indent && (/\d/.test(m[2]) ? 'ol' : 'ul') !== tag) break;
    if (m[1].length > indent) {
      const nested = listMd(lines, i, (next) => { i = next; });
      if (parts.length) parts[parts.length - 1] = parts[parts.length - 1].replace(/<\/li>$/, `${nested}</li>`);
      continue;
    }
    const text = m[3].replace(/^\[ \]\s*/, '☐ ').replace(/^\[[xX]\]\s*/, '☑ ');
    parts.push(`<li>${inlineMd(text)}</li>`);
    i += 1;
    while (i < lines.length && lines[i].trim() && !item.test(lines[i]) && /^\s{2,}/.test(lines[i])) {
      parts[parts.length - 1] = parts[parts.length - 1].replace(/<\/li>$/, `<br>${inlineMd(lines[i].trim())}</li>`);
      i += 1;
    }
    if (i < lines.length && !lines[i].trim() && i + 1 < lines.length && (lines[i + 1].match(item)?.[1].length ?? -1) >= indent) i += 1;
  }
  done(i);
  return `<${tag}>${parts.join('')}</${tag}>`;
}

// ---------- HTML ----------

// The main content of an HTML page and its title; h1 becomes the title, h1-h3 shift down to the app's h2-h4
export function htmlPage(html: string, fallbackTitle: string): { title: string; html: string } {
  const doc = new DOMParser().parseFromString(html, 'text/html');
  doc.querySelectorAll('script,style,noscript,nav,header .breadcrumbs,#breadcrumb-section,#footer,.pageSection.group,#attachments').forEach((n) => n.remove());
  const main = doc.querySelector('#main-content') || doc.querySelector('article') || doc.querySelector('.page-body') || doc.querySelector('main') || doc.body;
  const h1 = main.querySelector('h1') || doc.querySelector('#title-text') || doc.querySelector('h1');
  const titleText = (h1?.textContent || doc.title || '').replace(/^[^:]+ : /, '').trim();
  if (h1 && main.contains(h1)) h1.remove();
  main.querySelectorAll('h4,h5,h6').forEach((n) => renameTag(doc, n, 'h4'));
  main.querySelectorAll('h3').forEach((n) => renameTag(doc, n, 'h4'));
  main.querySelectorAll('h2').forEach((n) => renameTag(doc, n, 'h3'));
  main.querySelectorAll('h1').forEach((n) => renameTag(doc, n, 'h2'));
  // Notion writes to-dos as checkbox inputs, which the cleaner drops: keep them as ☐ / ☑
  main.querySelectorAll('input[type=checkbox]').forEach((n) => n.replaceWith(doc.createTextNode((n as HTMLInputElement).hasAttribute('checked') ? '☑ ' : '☐ ')));
  return { title: titleText || fallbackTitle, html: main.innerHTML };
}

function renameTag(doc: Document, el: Element, tag: string) {
  const next = doc.createElement(tag);
  next.innerHTML = el.innerHTML;
  el.replaceWith(next);
}

// ---------- Word .docx ----------

const W = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main';
const R = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const wAttr = (el: Element | null | undefined, name: string) => el?.getAttributeNS(W, name) ?? el?.getAttribute(`w:${name}`) ?? null;
const kids = (el: Element, local: string) => Array.from(el.children).filter((c) => c.localName === local);
const kid = (el: Element | null | undefined, local: string) => (el ? kids(el, local)[0] || null : null);
const isOn = (el: Element | null) => !!el && !['0', 'false', 'none'].includes(wAttr(el, 'val') || '');

export async function docxToHtml(buffer: ArrayBuffer): Promise<{ title: string; html: string }> {
  const { unzipSync, strFromU8 } = await import('fflate');
  const files = unzipSync(new Uint8Array(buffer), {
    filter: (f) => ['word/document.xml', 'word/numbering.xml', 'word/styles.xml', 'word/_rels/document.xml.rels', 'docProps/core.xml'].includes(f.name)
  });
  if (!files['word/document.xml']) throw new Error('This Word file has no document inside. Save it again as .docx and try again.');
  const parse = (name: string) => (files[name] ? new DOMParser().parseFromString(strFromU8(files[name]), 'application/xml') : null);
  const doc = parse('word/document.xml')!;
  const numbering = parse('word/numbering.xml');
  const styles = parse('word/styles.xml');
  const rels = parse('word/_rels/document.xml.rels');
  const core = files['docProps/core.xml'] ? strFromU8(files['docProps/core.xml']) : '';

  // Style id -> heading level (by style name, so "Heading 1" works in any template)
  const headingOf = new Map<string, number>();
  if (styles) Array.from(styles.getElementsByTagNameNS(W, 'style')).forEach((s) => {
    const name = (wAttr(kid(s, 'name'), 'val') || '').toLowerCase();
    const m = name.match(/^heading\s*(\d)$/);
    const id = wAttr(s, 'styleId') || '';
    if (m) headingOf.set(id, Number(m[1]));
    else if (name === 'title') headingOf.set(id, 0);
  });
  // numId -> ordered or bullet, per level
  const ordered = new Map<string, boolean>();
  if (numbering) {
    const abstract = new Map<string, Element>();
    Array.from(numbering.getElementsByTagNameNS(W, 'abstractNum')).forEach((a) => abstract.set(wAttr(a, 'abstractNumId') || '', a));
    Array.from(numbering.getElementsByTagNameNS(W, 'num')).forEach((n) => {
      const a = abstract.get(wAttr(kid(n, 'abstractNumId'), 'val') || '');
      if (!a) return;
      kids(a, 'lvl').forEach((lvl) => ordered.set(`${wAttr(n, 'numId')}:${wAttr(lvl, 'ilvl')}`, (wAttr(kid(lvl, 'numFmt'), 'val') || 'bullet') !== 'bullet'));
    });
  }
  const links = new Map<string, string>();
  if (rels) Array.from(rels.getElementsByTagName('Relationship')).forEach((r) => links.set(r.getAttribute('Id') || '', r.getAttribute('Target') || ''));

  const runs = (p: Element): string => Array.from(p.children).map((c) => {
    if (c.localName === 'hyperlink') {
      const href = links.get(c.getAttributeNS(R, 'id') || c.getAttribute('r:id') || '') || '';
      const inner = runs(c);
      return href ? `<a href="${esc(href)}">${inner}</a>` : inner;
    }
    if (c.localName === 'ins' || c.localName === 'smartTag' || c.localName === 'sdt' || c.localName === 'sdtContent' || c.localName === 'fldSimple') return runs(c);
    if (c.localName !== 'r') return '';
    let text = '';
    Array.from(c.children).forEach((t) => {
      if (t.localName === 't') text += esc(t.textContent || '');
      else if (t.localName === 'tab') text += ' ';
      else if (t.localName === 'br' || t.localName === 'cr') text += '<br>';
    });
    if (!text) return '';
    const rPr = kid(c, 'rPr');
    if (isOn(kid(rPr, 'b'))) text = `<strong>${text}</strong>`;
    if (isOn(kid(rPr, 'i'))) text = `<em>${text}</em>`;
    if (isOn(kid(rPr, 'u'))) text = `<u>${text}</u>`;
    if (isOn(kid(rPr, 'strike'))) text = `<s>${text}</s>`;
    return text;
  }).join('');

  const out: string[] = [];
  let title = '';
  // Open lists as a stack of [tag, level]
  const stack: string[] = [];
  const closeLists = (to = 0) => { while (stack.length > to) out.push(`</li></${stack.pop()}>`); };

  const block = (el: Element, into: string[]) => {
    if (el.localName === 'tbl') {
      const rows = kids(el, 'tr').map((tr) => `<tr>${kids(tr, 'tc').map((tc) => {
        const cell: string[] = [];
        Array.from(tc.children).forEach((c) => block(c, cell));
        return `<td>${cell.join('').replace(/^<p>([\s\S]*)<\/p>$/, '$1')}</td>`;
      }).join('')}</tr>`);
      into.push(`<table><tbody>${rows.join('')}</tbody></table>`);
      return;
    }
    if (el.localName === 'sdt') { Array.from(kid(el, 'sdtContent')?.children || []).forEach((c) => block(c, into)); return; }
    if (el.localName !== 'p') return;
    const pPr = kid(el, 'pPr');
    const content = runs(el);
    const style = wAttr(kid(pPr, 'pStyle'), 'val') || '';
    const level = headingOf.get(style) ?? (/^heading(\d)$/i.test(style) ? Number(style.slice(7)) : /^title$/i.test(style) ? 0 : undefined);
    if (level !== undefined) {
      if (level === 0 && !title) { title = content.replace(/<[^>]+>/g, '').trim(); return; }
      into.push(`<h${Math.min(Math.max(level + 1, 2), 4)}>${content}</h${Math.min(Math.max(level + 1, 2), 4)}>`);
      return;
    }
    if (content.replace(/<br>/g, '').trim()) into.push(`<p>${content}</p>`);
  };

  const body = doc.getElementsByTagNameNS(W, 'body')[0];
  Array.from(body?.children || []).forEach((el) => {
    const pPr = el.localName === 'p' ? kid(el, 'pPr') : null;
    const numPr = kid(pPr, 'numPr');
    const numId = wAttr(kid(numPr, 'numId'), 'val');
    if (numPr && numId && numId !== '0') {
      const lvl = Number(wAttr(kid(numPr, 'ilvl'), 'val') || 0);
      const tag = ordered.get(`${numId}:${lvl}`) ? 'ol' : 'ul';
      const depth = Math.min(lvl, 8) + 1;
      if (stack.length > depth) closeLists(depth);
      if (stack.length === depth) {
        if (stack[depth - 1] !== tag) { closeLists(depth - 1); stack.push(tag); out.push(`<${tag}><li>`); }
        else out.push('</li><li>');
      }
      while (stack.length < depth) { stack.push(tag); out.push(`<${tag}><li>`); }
      out.push(runs(el));
      return;
    }
    closeLists();
    block(el, out);
  });
  closeLists();
  const coreTitle = core.match(/<dc:title>([^<]*)<\/dc:title>/)?.[1]?.trim() || '';
  return { title: title || coreTitle, html: out.join('') };
}

// ---------- zips: Notion and Confluence exports ----------

type ZipFiles = Record<string, Uint8Array>;

async function unzip(buffer: ArrayBuffer): Promise<ZipFiles> {
  const { unzipSync } = await import('fflate');
  const all = unzipSync(new Uint8Array(buffer), { filter: (f) => /\.(md|markdown|html?|txt|zip)$/i.test(f.name) && !f.name.startsWith('__MACOSX/') });
  // Notion sometimes wraps the export in a second zip
  const inner = Object.keys(all).filter((n) => n.toLowerCase().endsWith('.zip'));
  if (inner.length && Object.keys(all).length === inner.length) {
    const merged: ZipFiles = {};
    for (const name of inner) Object.assign(merged, unzipSync(all[name], { filter: (f) => /\.(md|markdown|html?|txt)$/i.test(f.name) }));
    return merged;
  }
  return all;
}

const decode = (bytes: Uint8Array) => new TextDecoder().decode(bytes).replace(/\u0000/g, '');

// Confluence space export: index.html holds the page tree as nested lists of links
function confluencePages(files: ZipFiles): ImportPage[] | null {
  const indexName = Object.keys(files).find((n) => /(^|\/)index\.html?$/i.test(n) && /Confluence|pageSection|main-content/i.test(decode(files[n]).slice(0, 20000)));
  if (!indexName) return null;
  const dir = indexName.replace(/[^/]*$/, '');
  const index = new DOMParser().parseFromString(decode(files[indexName]), 'text/html');
  const pages: ImportPage[] = [];
  const seen = new Set<string>();
  const walk = (ul: Element, parent: string | null) => {
    kids(ul, 'li').forEach((li) => {
      const a = li.querySelector(':scope > a');
      const href = a?.getAttribute('href') || '';
      const path = dir + href;
      let key = parent;
      if (href && files[path] && !seen.has(path)) {
        seen.add(path);
        const page = htmlPage(decode(files[path]), a?.textContent?.trim() || titleFromName(href));
        pages.push({ key: path, title: page.title, html: page.html, parent, source: href });
        key = path;
      }
      li.querySelectorAll(':scope > ul').forEach((child) => walk(child, key));
    });
  };
  const roots = index.querySelectorAll('#main-content ul, .pageSection ul');
  const top = Array.from(roots).filter((ul) => !ul.parentElement?.closest('ul'));
  top.forEach((ul) => walk(ul, null));
  // Pages the index didn't list still come in, at the top
  Object.keys(files).filter((n) => n.startsWith(dir) && /\.html?$/i.test(n) && n !== indexName && !seen.has(n)).forEach((n) => {
    const page = htmlPage(decode(files[n]), titleFromName(n));
    pages.push({ key: n, title: page.title, html: page.html, parent: null, source: n.slice(dir.length) });
  });
  return pages.length ? pages : null;
}

// Notion (and any folder of pages): "A.md" + folder "A/" holding its sub-pages
function folderPages(files: ZipFiles): ImportPage[] {
  const names = Object.keys(files).filter((n) => /\.(md|markdown|html?|txt)$/i.test(n)).sort((a, b) => a.split('/').length - b.split('/').length || a.localeCompare(b));
  const byFolder = new Map<string, string>();
  names.forEach((n) => byFolder.set(stripExt(n), n));
  return names.map((name) => {
    const text = decode(files[name]);
    const kind = ext(name);
    const fallback = titleFromName(name);
    let title = fallback;
    let html: string;
    if (kind === 'md' || kind === 'markdown') {
      const h1 = text.match(/^\s*#\s+(.+)$/m);
      const body = h1 && text.trim().startsWith('#') && !text.trim().startsWith('##') ? text.replace(/^\s*#\s+.+$/m, '') : text;
      if (h1 && body !== text) title = h1[1].trim();
      html = markdownToHtml(body);
    } else if (kind === 'txt') {
      html = textToHtml(text);
    } else {
      const page = htmlPage(text, fallback);
      title = page.title; html = page.html;
    }
    const folder = name.includes('/') ? name.slice(0, name.lastIndexOf('/')) : '';
    const parent = folder ? byFolder.get(folder) || null : null;
    return { key: name, title, html, parent, source: name };
  });
}

// ---------- one entry point ----------

export async function readImportFile(file: File): Promise<ImportPage[]> {
  if (file.size === 0) throw new Error(`${file.name} is empty.`);
  if (file.size > MAX_IMPORT_BYTES) throw new Error(`${file.name} is over 50 MB. Split it and import the parts.`);
  const kind = ext(file.name);
  const fallback = titleFromName(file.name);
  const one = (title: string, html: string): ImportPage[] => [{ key: file.name, title: title || fallback, html, parent: null, source: file.name }];
  if (kind === 'docx') {
    const { title, html } = await docxToHtml(await file.arrayBuffer());
    return one(title, html);
  }
  if (kind === 'md' || kind === 'markdown') {
    const text = await file.text();
    const h1 = text.match(/^\s*#\s+(.+)$/);
    return one(h1 ? h1[1].trim() : fallback, markdownToHtml(h1 ? text.replace(/^\s*#\s+.+$/, '') : text));
  }
  if (kind === 'html' || kind === 'htm') {
    const page = htmlPage(await file.text(), fallback);
    return one(page.title, page.html);
  }
  if (kind === 'txt') return one(fallback, textToHtml(await file.text()));
  if (kind === 'zip') {
    const files = await unzip(await file.arrayBuffer());
    if (!Object.keys(files).length) throw new Error(`${file.name} has no Markdown, HTML or text pages inside.`);
    const pages = confluencePages(files) || folderPages(files);
    if (pages.length > MAX_PAGES) throw new Error(`${file.name} has ${pages.length} pages. Import up to ${MAX_PAGES} at a time.`);
    return pages;
  }
  if (kind === 'doc') throw new Error('Old Word .doc files can’t be read. Open it in Word and save it as .docx.');
  throw new Error(`${file.name}: add a Word (.docx), Markdown, HTML, text or .zip export file.`);
}
