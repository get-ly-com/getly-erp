// Browser only. Gets the plain text out of a contract file for the bulk import (migration 8500):
// PDF text layer through pdf.js, Word .docx by unzipping word/document.xml, .txt as is.
// A scanned PDF has no text layer; we return empty text and the import marks it "needs OCR" instead of guessing.

export const MAX_IMPORT_BYTES = 20 * 1024 * 1024;
export const MAX_TEXT = 200_000;
const MAX_PAGES = 200;

export const IMPORT_TYPES: Record<string, string> = {
  pdf: 'application/pdf',
  docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  txt: 'text/plain',
};

export const extensionOf = (name: string) => (name.includes('.') ? name.split('.').pop()!.toLowerCase() : '');

export async function sha256Hex(buffer: ArrayBuffer): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', buffer);
  return Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, '0')).join('');
}

const decodeXml = (s: string) => s
  .replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&apos;/g, "'")
  .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Number(n)))
  .replace(/&#x([0-9a-f]+);/gi, (_, n) => String.fromCodePoint(parseInt(n, 16)))
  .replace(/&amp;/g, '&');

async function docxText(buffer: ArrayBuffer): Promise<string> {
  const { unzipSync, strFromU8 } = await import('fflate');
  const files = unzipSync(new Uint8Array(buffer), { filter: (f) => f.name === 'word/document.xml' });
  const xml = files['word/document.xml'];
  if (!xml) throw new Error('This Word file has no document inside. Save it again as .docx and retry.');
  return decodeXml(strFromU8(xml)
    .replace(/<w:tab\/>/g, '\t')
    .replace(/<w:br\/>|<\/w:p>/g, '\n')
    .replace(/<[^>]+>/g, ''));
}

async function pdfText(buffer: ArrayBuffer): Promise<string> {
  const pdfjs = await import('pdfjs-dist');
  if (!pdfjs.GlobalWorkerOptions.workerSrc) {
    pdfjs.GlobalWorkerOptions.workerSrc = new URL('pdfjs-dist/build/pdf.worker.min.mjs', import.meta.url).toString();
  }
  const doc = await pdfjs.getDocument({ data: new Uint8Array(buffer) }).promise;
  const pages: string[] = [];
  let length = 0;
  for (let n = 1; n <= Math.min(doc.numPages, MAX_PAGES) && length < MAX_TEXT; n += 1) {
    const page = await doc.getPage(n);
    const content = await page.getTextContent();
    let line = '';
    const lines: string[] = [];
    for (const item of content.items as { str?: string; hasEOL?: boolean }[]) {
      line += item.str || '';
      if (item.hasEOL) { lines.push(line); line = ''; }
    }
    if (line) lines.push(line);
    const text = lines.join('\n');
    pages.push(text);
    length += text.length;
  }
  await doc.destroy();
  return pages.join('\n\n');
}

export async function readContractFile(file: File): Promise<{ buffer: ArrayBuffer; text: string; type: string }> {
  const type = IMPORT_TYPES[extensionOf(file.name)];
  if (!type) throw new Error('Add a PDF, Word (.docx) or text file. Old .doc files: save them as .docx first.');
  if (file.size > MAX_IMPORT_BYTES) throw new Error('Files can be up to 20 MB.');
  if (file.size === 0) throw new Error('This file is empty.');
  const buffer = await file.arrayBuffer();
  let text: string;
  if (type === IMPORT_TYPES.pdf) text = await pdfText(buffer);
  else if (type === IMPORT_TYPES.docx) text = await docxText(buffer);
  else text = new TextDecoder().decode(buffer);
  return { buffer, text: text.replace(/\u0000/g, '').slice(0, MAX_TEXT), type };
}
