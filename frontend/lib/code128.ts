// A small Code 128 barcode encoder (ISO/IEC 15417) that draws bars as SVG, so pages can print item and bin labels
// without a package. Uses code set B for text and switches to code set C for runs of four or more digits, which keeps
// numeric codes short. Only printable ASCII (space to ~) is accepted. Pair with lib/qr.ts for QR codes.

// Bar and space widths for symbol values 0 to 105; 106 is the stop pattern (with its final bar).
const PATTERNS = [
  '212222', '222122', '222221', '121223', '121322', '131222', '122213', '122312', '132212', '221213',
  '221312', '231212', '112232', '122132', '122231', '113222', '123122', '123221', '223211', '221132',
  '221231', '213212', '223112', '312131', '311222', '321122', '321221', '312212', '322112', '322211',
  '212123', '212321', '232121', '111323', '131123', '131321', '112313', '132113', '132311', '211313',
  '231113', '231311', '112133', '112331', '132131', '113123', '113321', '133121', '313121', '211331',
  '231131', '213113', '213311', '213131', '311123', '311321', '331121', '312113', '312311', '332111',
  '314111', '221411', '431111', '111224', '111422', '121124', '121421', '141122', '141221', '112214',
  '112412', '122114', '122411', '142112', '142211', '241211', '221114', '413111', '241112', '134111',
  '111242', '121142', '121241', '114212', '124112', '124211', '411212', '421112', '421211', '212141',
  '214121', '412121', '111143', '111341', '131141', '114113', '114311', '411113', '411311', '113141',
  '114131', '311141', '411131', '211412', '211214', '211232', '2331112'
];
const START_B = 104;
const START_C = 105;
const CODE_B = 100; // switch to set B while in set C
const CODE_C = 99; // switch to set C while in set B
const STOP = 106;

export const MAX_CODE128_LENGTH = 80;

// Why a code can't be drawn, or null when it can
export function code128Problem(text: string): string | null {
  if (!text) return 'Nothing to encode';
  if (text.length > MAX_CODE128_LENGTH) return `Keep barcodes under ${MAX_CODE128_LENGTH} characters`;
  for (let i = 0; i < text.length; i += 1) {
    const c = text.charCodeAt(i);
    if (c < 32 || c > 126) return 'Barcodes can only hold plain letters, numbers and symbols';
  }
  return null;
}

const digitRun = (text: string, from: number) => {
  let n = 0;
  while (from + n < text.length && text.charCodeAt(from + n) >= 48 && text.charCodeAt(from + n) <= 57) n += 1;
  return n;
};

// The symbol values: start, data, checksum and stop
export function code128Values(text: string): number[] {
  const problem = code128Problem(text);
  if (problem) throw new Error(problem);
  const values: number[] = [];
  let set: 'B' | 'C' | null = null;
  const useB = () => {
    if (set === 'B') return;
    values.push(set === null ? START_B : CODE_B);
    set = 'B';
  };
  const useC = () => {
    if (set === 'C') return;
    values.push(set === null ? START_C : CODE_C);
    set = 'C';
  };
  let i = 0;
  while (i < text.length) {
    const run = digitRun(text, i);
    if (set !== 'C' && run >= 4) {
      // An odd run: send one digit as text first, then the rest in pairs
      if (run % 2 === 1) {
        useB();
        values.push(text.charCodeAt(i) - 32);
        i += 1;
        continue;
      }
      useC();
    }
    if (set === 'C') {
      if (run >= 2) {
        values.push(Number(text.slice(i, i + 2)));
        i += 2;
        continue;
      }
    }
    useB();
    values.push(text.charCodeAt(i) - 32);
    i += 1;
  }
  let sum = values[0];
  for (let k = 1; k < values.length; k += 1) sum += values[k] * k;
  values.push(sum % 103, STOP);
  return values;
}

// The bars as a run of modules: '1' is a dark module, '0' a light one (no quiet zone)
export function code128Modules(text: string): string {
  let out = '';
  for (const v of code128Values(text)) {
    const widths = PATTERNS[v];
    for (let k = 0; k < widths.length; k += 1) out += (k % 2 === 0 ? '1' : '0').repeat(Number(widths[k]));
  }
  return out;
}

const esc = (v: string) => v.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c] as string));

// An SVG string of the barcode with a 10-module quiet zone each side and the text underneath (unless hideText)
export function code128Svg(text: string, opts: { height?: number; hideText?: boolean; className?: string } = {}): string {
  const modules = code128Modules(text);
  const quiet = 10;
  const barH = opts.height ?? 40;
  const textH = opts.hideText ? 0 : 11;
  const width = modules.length + quiet * 2;
  let rects = '';
  let x = 0;
  while (x < modules.length) {
    if (modules[x] === '1') {
      let w = 1;
      while (modules[x + w] === '1') w += 1;
      rects += `<rect x="${x + quiet}" y="0" width="${w}" height="${barH}"/>`;
      x += w;
    } else x += 1;
  }
  const label = opts.hideText ? '' : `<text x="${width / 2}" y="${barH + 9}" text-anchor="middle" font-family="monospace" font-size="9" fill="#000">${esc(text)}</text>`;
  const cls = opts.className ? ` class="${esc(opts.className)}"` : '';
  return `<svg viewBox="0 0 ${width} ${barH + textH}" xmlns="http://www.w3.org/2000/svg"${cls} shape-rendering="crispEdges" role="img" aria-label="Barcode ${esc(text)}"><rect width="${width}" height="${barH + textH}" fill="#fff"/><g fill="#000">${rects}</g>${label}</svg>`;
}
