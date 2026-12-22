import type { PDFDocument, PDFFont, PDFPage } from 'pdf-lib';
import type { CoverOptions } from '@/components/DocumentCovers';
import { LINE_HEIGHT, MAX_PAGES, type PageText, type Prep, listMark, wrapText } from '@/lib/signLayout';

// Makes the PDF people sign, in the browser: from pictures, from an invoice, quote or contract, and with the text and
// blank pages added while preparing it. The signing service (supabase/functions/esign) then stamps signatures on it.

const A4: [number, number] = [595.28, 841.89];
const LETTER: [number, number] = [612, 792];
const MARGIN = 50;
const INK: [number, number, number] = [0.09, 0.08, 0.06];
const GREY: [number, number, number] = [0.42, 0.4, 0.34];

const lib = () => import('pdf-lib');

export class PdfProblem extends Error {}

async function open(bytes: ArrayBuffer | Uint8Array): Promise<PDFDocument> {
  const { PDFDocument } = await lib();
  try {
    return await PDFDocument.load(bytes);
  } catch (err: any) {
    throw new PdfProblem(/encrypt/i.test(String(err?.message))
      ? 'This PDF is locked with a password. Save a copy without the password and add that.'
      : 'This file could not be read as a PDF. Save it again as a PDF and retry.');
  }
}

// ---------- Text, in any alphabet ----------

type Style = { size: number; font: PageText['font']; bold?: boolean; italic?: boolean };
const CSS_FONT = { sans: 'Helvetica, Arial, sans-serif', serif: '"Times New Roman", Times, serif', mono: '"Courier New", Courier, monospace' };

// The built-in PDF fonts only know Western letters. Other text (Arabic, Chinese, …) is drawn as a sharp picture instead.
class Pen {
  private fonts = new Map<string, PDFFont>();
  private pdf: PDFDocument;
  constructor(pdf: PDFDocument) { this.pdf = pdf; }

  async font(s: Style): Promise<PDFFont> {
    const { StandardFonts } = await lib();
    const names = {
      sans: ['Helvetica', 'HelveticaBold', 'HelveticaOblique', 'HelveticaBoldOblique'],
      serif: ['TimesRoman', 'TimesRomanBold', 'TimesRomanItalic', 'TimesRomanBoldItalic'],
      mono: ['Courier', 'CourierBold', 'CourierOblique', 'CourierBoldOblique']
    } as const;
    const name = names[s.font][(s.bold ? 1 : 0) + (s.italic ? 2 : 0)];
    const known = this.fonts.get(name);
    if (known) return known;
    const made = await this.pdf.embedFont(StandardFonts[name]);
    this.fonts.set(name, made);
    return made;
  }

  static fits(font: PDFFont, text: string) {
    try { font.encodeText(text); return true; } catch { return false; }
  }

  private static context(s: Style, scale: number) {
    const canvas = document.createElement('canvas');
    const g = canvas.getContext('2d')!;
    const font = `${s.italic ? 'italic ' : ''}${s.bold ? 'bold ' : ''}${s.size * scale}px ${CSS_FONT[s.font]}`;
    g.font = font;
    return { canvas, g, font };
  }

  async measure(s: Style): Promise<(text: string) => number> {
    const font = await this.font(s);
    let g: CanvasRenderingContext2D | null = null;
    return (text) => {
      if (Pen.fits(font, text)) return font.widthOfTextAtSize(text, s.size);
      g ||= Pen.context(s, 1).g;
      return g.measureText(text).width;
    };
  }

  // y is the text's baseline, from the bottom of the page as PDFs count
  async draw(page: PDFPage, text: string, x: number, y: number, s: Style, color: [number, number, number] = INK) {
    if (!text) return;
    const { rgb } = await lib();
    const font = await this.font(s);
    if (Pen.fits(font, text)) { page.drawText(text, { x, y, size: s.size, font, color: rgb(...color) }); return; }
    const scale = 4;
    const { canvas, g, font: css } = Pen.context(s, scale);
    const width = g.measureText(text).width;
    canvas.width = Math.ceil(width) + 2;
    canvas.height = Math.ceil(s.size * scale * 1.5);
    g.font = css;
    g.fillStyle = `rgb(${color.map((c) => Math.round(c * 255)).join(',')})`;
    g.fillText(text, 0, s.size * scale * 1.1);
    const png = await this.pdf.embedPng(canvas.toDataURL('image/png'));
    page.drawImage(png, { x, y: y - s.size * 0.4, width: canvas.width / scale, height: canvas.height / scale });
  }
}

// ---------- Uploaded files ----------

// Phone scans are often stored sideways or cropped. Redrawing those pages upright means a signature lands where it was placed.
async function straighten(pdf: PDFDocument): Promise<PDFDocument> {
  const { PDFDocument, degrees } = await lib();
  const odd = (p: PDFPage) => {
    const crop = p.getCropBox(), media = p.getMediaBox();
    return p.getRotation().angle % 360 !== 0 || crop.x !== 0 || crop.y !== 0 || media.x !== 0 || media.y !== 0
      || Math.abs(crop.width - media.width) > 0.5 || Math.abs(crop.height - media.height) > 0.5;
  };
  if (!pdf.getPages().some(odd)) return pdf;
  const out = await PDFDocument.create();
  for (const [n, page] of pdf.getPages().entries()) {
    if (!odd(page)) { out.addPage((await out.copyPages(pdf, [n]))[0]); continue; }
    const { x, y, width: w, height: h } = page.getCropBox();
    const angle = ((page.getRotation().angle % 360) + 360) % 360;
    const [drawn] = await out.embedPages([page], [{ left: x, bottom: y, right: x + w, top: y + h }]);
    const turned = angle === 90 || angle === 270;
    const place = angle === 90 ? { x: 0, y: w } : angle === 180 ? { x: w, y: h } : angle === 270 ? { x: h, y: 0 } : { x: 0, y: 0 };
    out.addPage(turned ? [h, w] : [w, h]).drawPage(drawn, { ...place, rotate: degrees(-angle) });
  }
  return out;
}

// Any picture the browser can show becomes a page. PNG and JPG keep their quality; WEBP and GIF are converted.
async function picturePage(pdf: PDFDocument, file: File) {
  const bytes = new Uint8Array(await file.arrayBuffer());
  const url = URL.createObjectURL(new Blob([bytes], { type: file.type }));
  try {
    const img = new Image();
    await new Promise((ok, bad) => { img.onload = ok; img.onerror = () => bad(new PdfProblem(`${file.name} could not be read as a picture.`)); img.src = url; });
    const max = 2400;
    const shrink = Math.min(1, max / Math.max(img.naturalWidth, img.naturalHeight));
    const canvas = document.createElement('canvas');
    canvas.width = Math.max(1, Math.round(img.naturalWidth * shrink));
    canvas.height = Math.max(1, Math.round(img.naturalHeight * shrink));
    const g = canvas.getContext('2d')!;
    g.fillStyle = '#fff';
    g.fillRect(0, 0, canvas.width, canvas.height);
    // Drawing through the browser also applies the turn that phone cameras store beside the picture
    g.drawImage(img, 0, 0, canvas.width, canvas.height);
    const embedded = await pdf.embedJpg(canvas.toDataURL('image/jpeg', 0.92));
    const size: [number, number] = canvas.width > canvas.height ? [A4[1], A4[0]] : A4;
    const scale = Math.min((size[0] - 40) / embedded.width, (size[1] - 40) / embedded.height);
    const w = embedded.width * scale, h = embedded.height * scale;
    pdf.addPage(size).drawImage(embedded, { x: (size[0] - w) / 2, y: (size[1] - h) / 2, width: w, height: h });
  } finally {
    URL.revokeObjectURL(url);
  }
}

const extension = (name: string) => (name.split('.').pop() || '').toLowerCase();

export async function filesToPdf(files: File[], imageTypes: string[]): Promise<Uint8Array> {
  const { PDFDocument } = await lib();
  const pdf = await PDFDocument.create();
  for (const file of files) {
    const ext = extension(file.name);
    if (ext === 'pdf') {
      const source = await straighten(await open(await file.arrayBuffer()));
      (await pdf.copyPages(source, source.getPageIndices())).forEach((p) => pdf.addPage(p));
    } else if (imageTypes.includes(ext)) {
      await picturePage(pdf, file);
    } else {
      throw new PdfProblem(`${file.name} can’t be used. Add a PDF${imageTypes.length ? ` or a picture (${imageTypes.join(', ').toUpperCase()})` : ''}.`);
    }
    if (pdf.getPageCount() > MAX_PAGES) throw new PdfProblem(`A document to sign can have up to ${MAX_PAGES} pages.`);
  }
  if (!pdf.getPageCount()) throw new PdfProblem('This file has no pages.');
  return pdf.save();
}

// A PDF already in Documents. Left exactly as it is unless a page had to be turned upright.
export async function tidyPdf(bytes: ArrayBuffer): Promise<{ bytes: Uint8Array; changed: boolean }> {
  const source = await open(bytes);
  if (source.getPageCount() > MAX_PAGES) throw new PdfProblem(`A document to sign can have up to ${MAX_PAGES} pages. This one has ${source.getPageCount()}.`);
  const pdf = await straighten(source);
  return pdf === source ? { bytes: new Uint8Array(bytes), changed: false } : { bytes: await pdf.save(), changed: true };
}

// ---------- Text and blank pages added while preparing ----------

export async function applyPrep(bytes: Uint8Array | ArrayBuffer, prep: Prep): Promise<Uint8Array> {
  const pdf = await open(bytes);
  const { rgb } = await lib();
  const last = pdf.getPage(pdf.getPageCount() - 1).getSize();
  for (let n = 0; n < prep.blanks; n += 1) pdf.addPage([last.width, last.height]);
  const pen = new Pen(pdf);
  for (const t of prep.texts) {
    if (!t.text.trim() || t.page < 1 || t.page > pdf.getPageCount()) continue;
    const page = pdf.getPage(t.page - 1);
    const { width: W, height: H } = page.getSize();
    const measure = await pen.measure(t);
    const indent = t.list === 'none' ? 0 : t.size * 1.6;
    const room = t.w * W - indent;
    let y = H - t.y * H - t.size;
    for (const [n, paragraph] of t.text.split('\n').entries()) {
      if (indent && paragraph.trim()) await pen.draw(page, listMark(t.list, n), t.x * W, y, t);
      for (const line of wrapText(paragraph, room, measure)) {
        const wide = measure(line);
        const x = t.x * W + indent + (t.align === 'center' ? (room - wide) / 2 : t.align === 'right' ? room - wide : 0);
        await pen.draw(page, line, x, y, t);
        if (t.underline && line) page.drawLine({ start: { x, y: y - t.size * 0.12 }, end: { x: x + wide, y: y - t.size * 0.12 }, thickness: t.size / 16, color: rgb(...INK) });
        y -= t.size * LINE_HEIGHT;
      }
    }
  }
  return pdf.save();
}

// ---------- From an invoice, a quote or a contract ----------

export type RecordSource = {
  type: 'invoice' | 'quote' | 'contract'; id: string; number: string | number; title: string; status: string; date: string | null; until: string | null;
  currency: string | null; lines?: any[]; subtotal?: number | null; tax?: number | null; total?: number | null; notes?: string | null; body?: string | null;
  customer: string | null; signer_name: string | null; signer_email: string | null; print: string; open_request: string | null;
};
export type Letterhead = {
  company?: string; legal_name?: string; address?: string | null; tax_label?: string; tax_number?: string | null; email?: string | null; phone?: string | null;
  payment_terms?: string | null; footer_note?: string | null; paper?: string; website?: string | null; accent_color?: string;
  options?: Partial<Record<RecordSource['type'], CoverOptions>>;
} | null;

const amount = (value: unknown, currency: string | null | undefined) => {
  const n = Number(value || 0);
  try { return new Intl.NumberFormat('en-GB', { style: 'currency', currency: currency || 'USD', currencyDisplay: 'code' }).format(n).replace(/\u00a0/g, ' '); } catch { return `${currency || ''} ${n.toFixed(2)}`.trim(); }
};
const longDate = (value: string | null | undefined) =>
  (value ? new Date(`${String(value).slice(0, 10)}T00:00:00Z`).toLocaleDateString('en-GB', { day: 'numeric', month: 'long', year: 'numeric', timeZone: 'UTC' }) : '');

// Writes down the page and starts a new one when it is full
class Writer {
  page: PDFPage; y: number; readonly width: number;
  private pdf: PDFDocument; private pen: Pen; private size: [number, number];
  constructor(pdf: PDFDocument, pen: Pen, size: [number, number]) {
    this.pdf = pdf; this.pen = pen; this.size = size;
    this.page = pdf.addPage(size); this.y = size[1] - MARGIN; this.width = size[0] - MARGIN * 2;
  }
  room(need: number) {
    if (this.y - need >= MARGIN) return;
    this.page = this.pdf.addPage(this.size);
    this.y = this.size[1] - MARGIN;
  }
  async text(text: string, s: Partial<Style> = {}, color = INK, x = 0, width = this.width - x) {
    const style: Style = { size: 10, font: 'sans', ...s };
    for (const line of wrapText(text, width, await this.pen.measure(style))) {
      this.room(style.size * LINE_HEIGHT);
      await this.pen.draw(this.page, line, MARGIN + x, this.y - style.size, style, color);
      this.y -= style.size * LINE_HEIGHT;
    }
  }
  async row(cells: { text: string; x: number; w: number; right?: boolean }[], s: Partial<Style> = {}, color = INK) {
    const style: Style = { size: 9.5, font: 'sans', ...s };
    const measure = await this.pen.measure(style);
    const wrapped = cells.map((c) => wrapText(c.text, c.w, measure));
    const lines = Math.max(...wrapped.map((w) => w.length));
    for (let n = 0; n < lines; n += 1) {
      this.room(style.size * LINE_HEIGHT);
      for (const [i, c] of cells.entries()) {
        const line = wrapped[i][n];
        if (line) await this.pen.draw(this.page, line, MARGIN + (c.right ? c.x + c.w - measure(line) : c.x), this.y - style.size, style, color);
      }
      this.y -= style.size * LINE_HEIGHT;
    }
    this.y -= 4;
  }
  async rule() {
    const { rgb } = await lib();
    this.page.drawLine({ start: { x: MARGIN, y: this.y }, end: { x: MARGIN + this.width, y: this.y }, thickness: 0.6, color: rgb(0.84, 0.81, 0.75) });
    this.y -= 8;
  }
  gap(points: number) { this.y -= points; }
}

async function priceTable(w: Writer, source: RecordSource) {
  const cols = { what: w.width - 235, qty: 45, price: 90, sum: 90 };
  const at = { qty: cols.what + 5, price: cols.what + 55, sum: cols.what + 145 };
  const cells = (what: string, qty: string, price: string, sum: string) => [
    { text: what, x: 0, w: cols.what }, { text: qty, x: at.qty, w: cols.qty, right: true },
    { text: price, x: at.price, w: cols.price, right: true }, { text: sum, x: at.sum, w: cols.sum, right: true }];
  await w.row(cells('Description', 'Qty', 'Price', 'Amount'), { bold: true }, GREY);
  await w.rule();
  for (const l of source.lines || []) {
    const qty = Number(l.quantity ?? 1), price = Number(l.unit_price ?? 0);
    const net = l.net ?? qty * price * (1 - Number(l.discount || 0) / 100);
    await w.row(cells(`${l.description || 'Item'}${Number(l.discount) ? ` (${Number(l.discount)}% off)` : ''}${l.optional ? ' (optional)' : ''}`, String(qty), amount(price, source.currency), amount(net, source.currency)));
  }
  await w.rule();
  const total = (label: string, value: unknown, bold = false) =>
    w.row([{ text: label, x: at.qty - 40, w: 140, right: true }, { text: amount(value, source.currency), x: at.sum, w: cols.sum, right: true }], { bold, size: bold ? 11 : 9.5 });
  if (source.subtotal != null) await total('Subtotal', source.subtotal);
  if (Number(source.tax || 0) !== 0) await total('Tax', source.tax);
  await total('Total', source.total, true);
}

const accentInk = (hex: string | undefined): [number, number, number] => {
  const m = /^#([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})$/i.exec(hex || '');
  return m ? [parseInt(m[1], 16) / 255, parseInt(m[2], 16) / 255, parseInt(m[3], 16) / 255] : INK;
};

// The cover or closing page set up at Setup > Documents (migration 9220), on a page of its own
async function coverPage(w: Writer, source: RecordSource, brand: Letterhead, part: 'cover' | 'closing') {
  const set = brand?.options?.[source.type];
  const isCover = part === 'cover';
  const height = w.y;
  await w.text(brand?.legal_name || brand?.company || '', { size: 15, bold: true });
  w.y = Math.min(w.y - 20, height * 0.66);
  const own = source.type === 'contract' ? source.title : source.type === 'quote' ? 'Quote' : 'Invoice';
  await w.text((isCover ? set?.cover_title || own : set?.closing_title) || 'Thank you', { size: 26, bold: true }, accentInk(brand?.accent_color));
  if (isCover) {
    w.gap(6);
    if (source.customer) await w.text(`Prepared for ${source.customer}`, { size: 13, bold: true });
    const details = [source.type === 'contract' ? '' : String(source.number), longDate(source.date)].filter(Boolean).join('   ·   ');
    if (details) await w.text(details, { size: 10 }, GREY);
  }
  const text = isCover ? set?.cover_text : set?.closing_text;
  if (text) { w.gap(14); await w.text(text, { size: 11 }); }
  const contact = [brand?.phone, brand?.email, brand?.website].filter(Boolean).join('   ·   ');
  if (contact) { w.gap(18); await w.text(contact, { size: 9 }, GREY); }
}

export async function recordToPdf(source: RecordSource, brand: Letterhead): Promise<{ bytes: Uint8Array; signPage: number; signY: number }> {
  const { PDFDocument } = await lib();
  const pdf = await PDFDocument.create();
  pdf.setTitle(source.title);
  const size = brand?.paper === 'Letter' ? LETTER : A4;
  const pen = new Pen(pdf);
  const covers = source.type === 'invoice' ? undefined : brand?.options?.[source.type];
  if (covers?.cover) await coverPage(new Writer(pdf, pen, size), source, brand, 'cover');
  const w = new Writer(pdf, pen, size);
  await w.text(brand?.legal_name || brand?.company || '', { size: 15, bold: true });
  for (const line of [brand?.address, brand?.tax_number ? `${brand.tax_label || 'Tax number'}: ${brand.tax_number}` : '', [brand?.email, brand?.phone].filter(Boolean).join('  ')]) {
    if (line) await w.text(line, { size: 9 }, GREY);
  }
  w.gap(16);
  await w.text(source.type === 'contract' ? source.title : `${source.type === 'quote' ? 'Quote' : 'Invoice'} ${source.number}`, { size: 18, bold: true });
  if (source.customer) await w.text(`For ${source.customer}`, { size: 11 });
  const dates = source.type === 'contract'
    ? [source.date ? `Starts ${longDate(source.date)}` : '', source.until ? `Ends ${longDate(source.until)}` : '']
    : [longDate(source.date), source.until ? `${source.type === 'quote' ? 'Valid until' : 'Due'} ${longDate(source.until)}` : ''];
  if (dates.some(Boolean)) await w.text(dates.filter(Boolean).join('   ·   '), { size: 9.5 }, GREY);
  w.gap(14);
  if (source.type === 'contract') await w.text(source.body || '', { size: 10.5 });
  else await priceTable(w, source);
  if (source.notes) { w.gap(10); await w.text(source.notes, { size: 9.5 }); }
  if (source.type !== 'contract' && brand?.payment_terms) { w.gap(8); await w.text(brand.payment_terms, { size: 9 }, GREY); }
  if (brand?.footer_note) { w.gap(8); await w.text(brand.footer_note, { size: 9 }, GREY); }
  // Leaves room to sign, on the last page or a new one
  w.gap(24);
  w.room(110);
  await w.text('Signature', { size: 9 }, GREY);
  const signPage = pdf.getPageCount(), signY = (size[1] - w.y + 4) / size[1];
  if (covers?.closing) await coverPage(new Writer(pdf, pen, size), source, brand, 'closing');
  return { bytes: await pdf.save(), signPage, signY };
}

export async function sha256Hex(bytes: ArrayBuffer | Uint8Array): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', bytes as BufferSource);
  return Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, '0')).join('');
}
