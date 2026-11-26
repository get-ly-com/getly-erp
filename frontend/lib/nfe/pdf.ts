// A very small PDF writer for the DANFE: text in Helvetica (WinAnsi, so Portuguese accents print),
// lines, boxes and filled rectangles (for barcodes and QR codes). Hand-built so it needs no library.
// Coordinates are in millimetres from the top-left corner. Server only.

const MM = 72 / 25.4;

// Helvetica advance widths (per 1000 em) for the characters we use most; anything else counts as 556
const W: Record<string, number> = { ' ': 278, '.': 278, ',': 278, ':': 278, ';': 278, '-': 333, '/': 278, '(': 333, ')': 333, '|': 260, '%': 889, 'I': 278, 'i': 222, 'l': 222, 'j': 222, 'f': 278, 't': 278, 'r': 333, 'M': 833, 'W': 944, 'm': 833, 'w': 722 };
const upper = /[A-ZÀ-Ý]/;
export function textWidth(s: string, size: number, bold = false): number {
  let w = 0;
  for (const ch of s) w += W[ch] ?? (upper.test(ch) ? 667 : /[0-9]/.test(ch) ? 556 : 520);
  return (w * size * (bold ? 1.05 : 1)) / 1000 / MM;
}

const winAnsi = (s: string) => {
  let out = '';
  for (const ch of s) {
    const c = ch.charCodeAt(0);
    if (c >= 0x20 && c <= 0x7e) out += ch === '(' || ch === ')' || ch === '\\' ? `\\${ch}` : ch;
    else if (c >= 0xa0 && c <= 0xff) out += `\\${c.toString(8).padStart(3, '0')}`;
    else if (ch === '–' || ch === '—') out += '-';
    else if (ch === '’' || ch === '‘') out += "'";
    else if (ch === '“' || ch === '”') out += '"';
    else out += '?';
  }
  return out;
};

export class Pdf {
  private pages: string[][] = [];
  private cur: string[] = [];
  readonly w: number;
  readonly h: number;
  constructor(widthMm = 210, heightMm = 297) { this.w = widthMm; this.h = heightMm; this.addPage(); }

  addPage() { this.cur = []; this.pages.push(this.cur); }
  private y(mm: number) { return ((this.h - mm) * MM).toFixed(2); }
  private x(mm: number) { return (mm * MM).toFixed(2); }

  text(x: number, y: number, s: string, size = 7, opts: { bold?: boolean; align?: 'left' | 'right' | 'center'; maxWidth?: number; gray?: number } = {}) {
    let str = s;
    if (opts.maxWidth) while (str.length > 1 && textWidth(str, size, opts.bold) > opts.maxWidth) str = str.slice(0, -1);
    const tw = textWidth(str, size, opts.bold);
    const left = opts.align === 'right' ? x - tw : opts.align === 'center' ? x - tw / 2 : x;
    const color = opts.gray != null ? `${opts.gray} g ` : '';
    this.cur.push(`BT ${color}/${opts.bold ? 'F2' : 'F1'} ${size} Tf ${this.x(left)} ${this.y(y)} Td (${winAnsi(str)}) Tj ET${opts.gray != null ? ' 0 g' : ''}`);
  }

  // Wraps text into a box width; returns the number of lines written
  para(x: number, y: number, width: number, s: string, size = 7, lineGap = 1.3, maxLines = 99): number {
    const words = s.split(/\s+/).filter(Boolean);
    let line = '';
    let n = 0;
    const lh = (size * lineGap) / MM;
    for (const word of words) {
      const next = line ? `${line} ${word}` : word;
      if (textWidth(next, size) > width && line) {
        if (n >= maxLines) return n;
        this.text(x, y + n * lh, line, size); n++; line = word;
      } else line = next;
    }
    if (line && n < maxLines) { this.text(x, y + n * lh, line, size); n++; }
    return n;
  }

  box(x: number, y: number, w: number, h: number, lineWidth = 0.4) {
    this.cur.push(`${lineWidth} w ${this.x(x)} ${this.y(y + h)} ${(w * MM).toFixed(2)} ${(h * MM).toFixed(2)} re S`);
  }
  line(x1: number, y1: number, x2: number, y2: number, lineWidth = 0.3, dash = false) {
    this.cur.push(`${dash ? '[2 2] 0 d ' : ''}${lineWidth} w ${this.x(x1)} ${this.y(y1)} m ${this.x(x2)} ${this.y(y2)} l S${dash ? ' [] 0 d' : ''}`);
  }
  fill(x: number, y: number, w: number, h: number) {
    this.cur.push(`${this.x(x)} ${this.y(y + h)} ${(w * MM).toFixed(3)} ${(h * MM).toFixed(3)} re f`);
  }

  // A labelled field the DANFE way: small caption at the top, value below
  field(x: number, y: number, w: number, h: number, label: string, value: string, opts: { size?: number; align?: 'left' | 'right' | 'center'; bold?: boolean } = {}) {
    this.box(x, y, w, h, 0.3);
    this.text(x + 0.8, y + 2.2, label.toUpperCase(), 4.6);
    const size = opts.size ?? 7;
    const ax = opts.align === 'right' ? x + w - 0.8 : opts.align === 'center' ? x + w / 2 : x + 0.8;
    this.text(ax, y + h - 1.2, value, size, { align: opts.align, maxWidth: w - 1.6, bold: opts.bold });
  }

  // Barcode from a run of modules ('1' dark)
  bars(x: number, y: number, w: number, h: number, modules: string) {
    const mw = w / modules.length;
    let i = 0;
    while (i < modules.length) {
      if (modules[i] === '1') { let j = i; while (j < modules.length && modules[j] === '1') j++; this.fill(x + i * mw, y, (j - i) * mw, h); i = j; } else i++;
    }
  }

  // QR code from a boolean matrix
  qr(x: number, y: number, size: number, matrix: boolean[][]) {
    const n = matrix.length;
    const m = size / n;
    for (let r = 0; r < n; r++) for (let c = 0; c < n; c++) if (matrix[r][c]) this.fill(x + c * m, y + r * m, m + 0.01, m + 0.01);
  }

  // Diagonal light-grey watermark across the page
  watermark(s: string) {
    const cx = this.w / 2;
    const cy = this.h / 2;
    this.cur.push(`q 0.85 g BT /F2 34 Tf 0.819 0.574 -0.574 0.819 ${this.x(cx - 70)} ${this.y(cy + 30)} Tm (${winAnsi(s)}) Tj ET Q`);
  }

  output(): Buffer {
    const objs: string[] = [];
    const add = (s: string) => { objs.push(s); return objs.length; };
    const catalog = add('');
    const pagesId = add('');
    const f1 = add('<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>');
    const f2 = add('<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>');
    const kids: number[] = [];
    for (const p of this.pages) {
      const content = p.join('\n');
      const c = add(`<< /Length ${Buffer.byteLength(content, 'latin1')} >>\nstream\n${content}\nendstream`);
      kids.push(add(`<< /Type /Page /Parent ${pagesId} 0 R /MediaBox [0 0 ${(this.w * MM).toFixed(2)} ${(this.h * MM).toFixed(2)}] /Resources << /Font << /F1 ${f1} 0 R /F2 ${f2} 0 R >> >> /Contents ${c} 0 R >>`));
    }
    objs[catalog - 1] = `<< /Type /Catalog /Pages ${pagesId} 0 R >>`;
    objs[pagesId - 1] = `<< /Type /Pages /Kids [${kids.map((k) => `${k} 0 R`).join(' ')}] /Count ${kids.length} >>`;
    let body = '%PDF-1.4\n%\xe2\xe3\xcf\xd3\n';
    const offsets: number[] = [];
    objs.forEach((o, i) => { offsets.push(Buffer.byteLength(body, 'latin1')); body += `${i + 1} 0 obj\n${o}\nendobj\n`; });
    const xref = Buffer.byteLength(body, 'latin1');
    body += `xref\n0 ${objs.length + 1}\n0000000000 65535 f \n${offsets.map((o) => `${String(o).padStart(10, '0')} 00000 n \n`).join('')}`;
    body += `trailer\n<< /Size ${objs.length + 1} /Root ${catalog} 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
    return Buffer.from(body, 'latin1');
  }
}
