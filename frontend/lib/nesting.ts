// Cutting-list nesting: packs cut pieces onto stock bars with best-fit decreasing (longest first, into the bar it fills most),
// allowing for the saw kerf between cuts. Good enough for steel sections, pipe and timber.
//   nest(parsePieces('2400 x 3\n1200 x 5'), 6000, 3)

export type Piece = { length: number; qty: number };
export type Bar = { cuts: number[]; used: number; offcut: number };
export type Nesting = { bars: Bar[]; stock: number; kerf: number; pieces: number; totalCut: number; waste: number; wastePct: number; tooLong: number[] };

// Lines like "2400 x 3", "2400x3", "2400 * 3", "3 @ 2400" or just "2400"
export function parsePieces(text: string): Piece[] {
  const out: Piece[] = [];
  for (const raw of (text || '').split(/\r?\n/)) {
    const line = raw.trim().toLowerCase();
    if (!line) continue;
    let m = line.match(/^(\d+(?:\.\d+)?)\s*(?:mm)?\s*[x×*]\s*(\d+)/);
    if (m) { out.push({ length: Number(m[1]), qty: Number(m[2]) }); continue; }
    m = line.match(/^(\d+)\s*@\s*(\d+(?:\.\d+)?)/);
    if (m) { out.push({ length: Number(m[2]), qty: Number(m[1]) }); continue; }
    m = line.match(/^(\d+(?:\.\d+)?)/);
    if (m) out.push({ length: Number(m[1]), qty: 1 });
  }
  return out.filter((p) => p.length > 0 && p.qty > 0 && p.qty <= 10000);
}

export function nest(pieces: Piece[], stock: number, kerf = 3): Nesting {
  const all: number[] = [];
  const tooLong: number[] = [];
  for (const p of pieces) for (let i = 0; i < p.qty; i += 1) (p.length > stock ? tooLong : all).push(p.length);
  all.sort((a, b) => b - a);
  const bars: Bar[] = [];
  for (const len of all) {
    // A piece needs its length plus a kerf, unless it is the first cut on the bar
    let best = -1;
    let bestLeft = Infinity;
    bars.forEach((bar, i) => {
      const need = len + (bar.cuts.length ? kerf : 0);
      const left = stock - bar.used - need;
      if (left >= 0 && left < bestLeft) { best = i; bestLeft = left; }
    });
    if (best === -1) bars.push({ cuts: [len], used: len, offcut: stock - len });
    else {
      const bar = bars[best];
      bar.used += len + kerf;
      bar.cuts.push(len);
      bar.offcut = stock - bar.used;
    }
  }
  const totalCut = all.reduce((s, l) => s + l, 0);
  const waste = bars.length * stock - totalCut;
  return { bars, stock, kerf, pieces: all.length, totalCut, waste, wastePct: bars.length ? (waste / (bars.length * stock)) * 100 : 0, tooLong };
}
