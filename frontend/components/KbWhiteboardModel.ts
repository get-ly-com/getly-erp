// kb-whiteboard (8478): shapes, geometry, templates and export for knowledge base whiteboards.
// Pure functions only (no React, no network), so the board, the live session and export all share them.

export type ShapeType = 'sticky' | 'text' | 'rect' | 'ellipse' | 'diamond' | 'arrow' | 'pen';
export type Point = [number, number];

export type Shape = {
  id: string;
  type: ShapeType;
  x: number; y: number; w: number; h: number;
  z: number;
  text?: string;
  color?: string;          // sticky paper colour, or line colour for other shapes
  fill?: string;           // fill for rect / ellipse / diamond
  points?: Point[];        // pen: points relative to x,y. arrow: free end points in world space [start, end]
  from?: string | null;    // arrow: attached shape ids
  to?: string | null;
};

export type BoardDoc = { shapes: Shape[] };

export const MAX_SHAPES = 2000;
export const STICKY_COLORS = [
  { name: 'Yellow', value: '#fef08a' }, { name: 'Pink', value: '#fbcfe8' }, { name: 'Green', value: '#bbf7d0' },
  { name: 'Blue', value: '#bfdbfe' }, { name: 'Orange', value: '#fed7aa' }, { name: 'Purple', value: '#e9d5ff' }
];
export const LINE_COLORS = [
  { name: 'Dark', value: '#1f2937' }, { name: 'Blue', value: '#2563eb' }, { name: 'Red', value: '#dc2626' },
  { name: 'Green', value: '#059669' }, { name: 'Purple', value: '#7c3aed' }
];
export const FONT = 'Inter, system-ui, -apple-system, Segoe UI, Roboto, sans-serif';

export const newShapeId = () =>
  (typeof crypto !== 'undefined' && 'randomUUID' in crypto ? crypto.randomUUID() : `${Date.now()}-${Math.random()}`).replace(/-/g, '').slice(0, 14);

// ---------- reading a saved board safely ----------

const num = (v: unknown, fallback = 0) => (typeof v === 'number' && Number.isFinite(v) ? v : fallback);
const TYPES: ShapeType[] = ['sticky', 'text', 'rect', 'ellipse', 'diamond', 'arrow', 'pen'];
const COLOR_RE = /^#[0-9a-fA-F]{3,8}$/;

export function cleanShape(raw: any): Shape | null {
  if (!raw || typeof raw !== 'object' || typeof raw.id !== 'string' || !TYPES.includes(raw.type)) return null;
  const s: Shape = {
    id: raw.id.slice(0, 40), type: raw.type,
    x: num(raw.x), y: num(raw.y), w: Math.max(1, num(raw.w, 1)), h: Math.max(1, num(raw.h, 1)), z: num(raw.z)
  };
  if (typeof raw.text === 'string') s.text = raw.text.slice(0, 5000);
  if (typeof raw.color === 'string' && COLOR_RE.test(raw.color)) s.color = raw.color;
  if (typeof raw.fill === 'string' && (COLOR_RE.test(raw.fill) || raw.fill === 'none')) s.fill = raw.fill;
  if (Array.isArray(raw.points)) {
    s.points = raw.points.slice(0, 4000).filter((p: any) => Array.isArray(p) && p.length === 2).map((p: any) => [num(p[0]), num(p[1])] as Point);
  }
  if (typeof raw.from === 'string') s.from = raw.from;
  if (typeof raw.to === 'string') s.to = raw.to;
  return s;
}

export const cleanDoc = (raw: any): BoardDoc => ({
  shapes: (Array.isArray(raw?.shapes) ? raw.shapes : []).map(cleanShape).filter(Boolean).slice(0, MAX_SHAPES) as Shape[]
});

// ---------- geometry ----------

export type Box = { x: number; y: number; w: number; h: number };

export const center = (s: Box): Point => [s.x + s.w / 2, s.y + s.h / 2];

// Where the line from the centre of a box towards a point leaves the box (arrows end on the edge, not the middle)
export function edgePoint(s: Shape, toward: Point): Point {
  const [cx, cy] = center(s);
  const dx = toward[0] - cx;
  const dy = toward[1] - cy;
  if (!dx && !dy) return [cx, cy];
  const hw = s.w / 2 + 4;
  const hh = s.h / 2 + 4;
  if (s.type === 'ellipse') {
    const t = 1 / Math.sqrt((dx * dx) / (hw * hw) + (dy * dy) / (hh * hh));
    return [cx + dx * t, cy + dy * t];
  }
  if (s.type === 'diamond') {
    const t = 1 / (Math.abs(dx) / hw + Math.abs(dy) / hh);
    return [cx + dx * t, cy + dy * t];
  }
  const t = Math.min(hw / Math.abs(dx || 1e-9), hh / Math.abs(dy || 1e-9));
  return [cx + dx * t, cy + dy * t];
}

// Start and end of an arrow, following attached shapes
export function arrowEnds(a: Shape, byId: Map<string, Shape>): [Point, Point] {
  const pts = a.points && a.points.length >= 2 ? a.points : [[a.x, a.y], [a.x + a.w, a.y + a.h]] as Point[];
  const from = a.from ? byId.get(a.from) : undefined;
  const to = a.to ? byId.get(a.to) : undefined;
  const rawStart: Point = from ? center(from) : pts[0];
  const rawEnd: Point = to ? center(to) : pts[pts.length - 1];
  const start = from ? edgePoint(from, rawEnd) : rawStart;
  const end = to ? edgePoint(to, rawStart) : rawEnd;
  return [start, end];
}

export function boundsOf(shapes: Shape[], byId: Map<string, Shape>): Box | null {
  if (!shapes.length) return null;
  let x1 = Infinity; let y1 = Infinity; let x2 = -Infinity; let y2 = -Infinity;
  shapes.forEach((s) => {
    if (s.type === 'arrow') {
      const [a, b] = arrowEnds(s, byId);
      x1 = Math.min(x1, a[0], b[0]); y1 = Math.min(y1, a[1], b[1]); x2 = Math.max(x2, a[0], b[0]); y2 = Math.max(y2, a[1], b[1]);
    } else {
      x1 = Math.min(x1, s.x); y1 = Math.min(y1, s.y); x2 = Math.max(x2, s.x + s.w); y2 = Math.max(y2, s.y + s.h);
    }
  });
  return { x: x1, y: y1, w: Math.max(1, x2 - x1), h: Math.max(1, y2 - y1) };
}

export const intersects = (a: Box, b: Box) => a.x < b.x + b.w && a.x + a.w > b.x && a.y < b.y + b.h && a.y + a.h > b.y;

// Topmost non-arrow shape under a point
export function shapeAt(shapes: Shape[], p: Point, skip?: Set<string>): Shape | null {
  for (let i = shapes.length - 1; i >= 0; i -= 1) {
    const s = shapes[i];
    if (s.type === 'arrow' || skip?.has(s.id)) continue;
    if (p[0] >= s.x && p[0] <= s.x + s.w && p[1] >= s.y && p[1] <= s.y + s.h) return s;
  }
  return null;
}

// Distance from a point to a line segment (for picking arrows)
export function segmentDistance(p: Point, a: Point, b: Point) {
  const dx = b[0] - a[0];
  const dy = b[1] - a[1];
  const len = dx * dx + dy * dy;
  const t = len ? Math.max(0, Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / len)) : 0;
  return Math.hypot(p[0] - (a[0] + t * dx), p[1] - (a[1] + t * dy));
}

// ---------- text ----------

export const fontSizeOf = (s: Shape) => (s.type === 'text' ? 20 : s.type === 'sticky' ? 16 : 15);

// Word wrap by estimated width, so text is plain SVG (exports cleanly to PNG and SVG)
export function wrapText(text: string, width: number, fontSize: number, maxLines: number): string[] {
  const perLine = Math.max(4, Math.floor(width / (fontSize * 0.56)));
  const out: string[] = [];
  (text || '').split('\n').forEach((para) => {
    let line = '';
    para.split(/\s+/).filter(Boolean).forEach((word) => {
      let w = word;
      while (w.length > perLine) {
        if (line) { out.push(line); line = ''; }
        out.push(w.slice(0, perLine));
        w = w.slice(perLine);
      }
      if (!line) line = w;
      else if ((line + ' ' + w).length <= perLine) line += ` ${w}`;
      else { out.push(line); line = w; }
    });
    out.push(line);
  });
  if (out.length > maxLines) return [...out.slice(0, maxLines - 1), `${out[maxLines - 1].slice(0, Math.max(0, perLine - 1))}…`];
  return out;
}

export const penPath = (points: Point[], ox = 0, oy = 0) =>
  points.length ? `M${points.map((p) => `${(p[0] + ox).toFixed(1)} ${(p[1] + oy).toFixed(1)}`).join(' L')}` : '';

// ---------- templates ----------

export type TemplateKey = 'blank' | 'retro' | 'brainstorm' | 'flowchart' | 'swot';
export const TEMPLATES: { key: TemplateKey; name: string; line: string }[] = [
  { key: 'blank', name: 'Blank', line: 'An empty board' },
  { key: 'retro', name: 'Retrospective', line: 'Went well, to improve, actions' },
  { key: 'brainstorm', name: 'Brainstorm', line: 'A question in the middle, ideas around it' },
  { key: 'flowchart', name: 'Flowchart', line: 'Start, steps, a decision and an end' },
  { key: 'swot', name: 'SWOT', line: 'Strengths, weaknesses, opportunities, threats' }
];

export function templateShapes(key: TemplateKey): Shape[] {
  let z = 0;
  const mk = (s: Omit<Shape, 'id' | 'z'>): Shape => ({ ...s, id: newShapeId(), z: (z += 1) });
  const out: Shape[] = [];
  if (key === 'retro') {
    [['Went well', '#bbf7d0'], ['To improve', '#fbcfe8'], ['Actions', '#bfdbfe']].forEach(([title, color], i) => {
      out.push(mk({ type: 'rect', x: i * 340, y: 0, w: 320, h: 620, color: '#94a3b8', fill: '#f8fafc' }));
      out.push(mk({ type: 'text', x: i * 340 + 16, y: 12, w: 288, h: 36, text: title }));
      out.push(mk({ type: 'sticky', x: i * 340 + 30, y: 70, w: 160, h: 120, color, text: 'Add a note' }));
    });
  } else if (key === 'brainstorm') {
    const hub = mk({ type: 'ellipse', x: 260, y: 200, w: 240, h: 120, color: '#2563eb', fill: '#eff6ff', text: 'What are we solving?' });
    out.push(hub);
    [[0, 0], [560, 0], [0, 380], [560, 380]].forEach(([x, y], i) => {
      const note = mk({ type: 'sticky', x, y, w: 180, h: 120, color: STICKY_COLORS[i].value, text: `Idea ${i + 1}` });
      out.push(note);
      out.push(mk({ type: 'arrow', x: 0, y: 0, w: 1, h: 1, color: '#64748b', from: hub.id, to: note.id }));
    });
  } else if (key === 'flowchart') {
    const start = mk({ type: 'ellipse', x: 0, y: 0, w: 180, h: 70, color: '#059669', fill: '#ecfdf5', text: 'Start' });
    const step = mk({ type: 'rect', x: 0, y: 140, w: 180, h: 80, color: '#1f2937', fill: '#ffffff', text: 'Do the first step' });
    const ask = mk({ type: 'diamond', x: -10, y: 290, w: 200, h: 130, color: '#d97706', fill: '#fffbeb', text: 'All good?' });
    const fix = mk({ type: 'rect', x: 300, y: 315, w: 180, h: 80, color: '#1f2937', fill: '#ffffff', text: 'Fix it' });
    const end = mk({ type: 'ellipse', x: 0, y: 500, w: 180, h: 70, color: '#dc2626', fill: '#fef2f2', text: 'End' });
    out.push(start, step, ask, fix, end);
    [[start, step], [step, ask], [ask, end], [ask, fix], [fix, step]].forEach(([a, b]) =>
      out.push(mk({ type: 'arrow', x: 0, y: 0, w: 1, h: 1, color: '#475569', from: a.id, to: b.id })));
    out.push(mk({ type: 'text', x: 20, y: 440, w: 60, h: 28, text: 'Yes' }));
    out.push(mk({ type: 'text', x: 210, y: 320, w: 60, h: 28, text: 'No' }));
  } else if (key === 'swot') {
    [['Strengths', '#bbf7d0'], ['Weaknesses', '#fbcfe8'], ['Opportunities', '#bfdbfe'], ['Threats', '#fed7aa']].forEach(([title, color], i) => {
      const x = (i % 2) * 420;
      const y = Math.floor(i / 2) * 340;
      out.push(mk({ type: 'rect', x, y, w: 400, h: 320, color: '#94a3b8', fill: '#f8fafc' }));
      out.push(mk({ type: 'text', x: x + 16, y: y + 12, w: 360, h: 36, text: title }));
      out.push(mk({ type: 'sticky', x: x + 30, y: y + 70, w: 160, h: 120, color, text: 'Add a note' }));
    });
  }
  return out;
}

// ---------- export ----------

const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

function textSvg(s: Shape) {
  if (!s.text) return '';
  const size = fontSizeOf(s);
  const pad = s.type === 'text' ? 2 : 12;
  const maxLines = Math.max(1, Math.floor((s.h - pad) / (size * 1.3)));
  const lines = wrapText(s.text, s.w - pad * 2, size, maxLines);
  const left = s.type === 'text' || s.type === 'sticky';
  const x = left ? s.x + pad : s.x + s.w / 2;
  const top = left ? s.y + pad + size : s.y + s.h / 2 - ((lines.length - 1) * size * 1.3) / 2 + size * 0.35;
  return `<text x="${x}" y="${top}" font-family="${FONT}" font-size="${size}" fill="#111827"${left ? '' : ' text-anchor="middle"'}${s.type === 'text' ? ' font-weight="600"' : ''}>${
    lines.map((l, i) => `<tspan x="${x}" dy="${i ? size * 1.3 : 0}">${esc(l)}</tspan>`).join('')}</text>`;
}

export function shapeSvg(s: Shape, byId: Map<string, Shape>): string {
  const stroke = s.color || '#1f2937';
  switch (s.type) {
    case 'sticky':
      return `<rect x="${s.x}" y="${s.y}" width="${s.w}" height="${s.h}" rx="4" fill="${s.color || '#fef08a'}" stroke="rgba(0,0,0,0.12)"/>${textSvg(s)}`;
    case 'text':
      return textSvg(s);
    case 'rect':
      return `<rect x="${s.x}" y="${s.y}" width="${s.w}" height="${s.h}" rx="6" fill="${s.fill || '#ffffff'}" stroke="${stroke}" stroke-width="2"/>${textSvg(s)}`;
    case 'ellipse':
      return `<ellipse cx="${s.x + s.w / 2}" cy="${s.y + s.h / 2}" rx="${s.w / 2}" ry="${s.h / 2}" fill="${s.fill || '#ffffff'}" stroke="${stroke}" stroke-width="2"/>${textSvg(s)}`;
    case 'diamond': {
      const [cx, cy] = center(s);
      return `<polygon points="${cx},${s.y} ${s.x + s.w},${cy} ${cx},${s.y + s.h} ${s.x},${cy}" fill="${s.fill || '#ffffff'}" stroke="${stroke}" stroke-width="2"/>${textSvg(s)}`;
    }
    case 'arrow': {
      const [a, b] = arrowEnds(s, byId);
      return `<line x1="${a[0]}" y1="${a[1]}" x2="${b[0]}" y2="${b[1]}" stroke="${stroke}" stroke-width="2" marker-end="url(#wb-head-${stroke.slice(1)})"/>`;
    }
    case 'pen':
      return `<path d="${penPath(s.points || [], s.x, s.y)}" fill="none" stroke="${stroke}" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/>`;
    default:
      return '';
  }
}

export const arrowMarker = (color: string) =>
  `<marker id="wb-head-${color.slice(1)}" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="8" markerHeight="8" orient="auto-start-reverse"><path d="M0 0 L10 5 L0 10 z" fill="${color}"/></marker>`;

export function boardSvg(shapes: Shape[]): { svg: string; width: number; height: number } {
  const byId = new Map(shapes.map((s) => [s.id, s]));
  const box = boundsOf(shapes, byId) || { x: 0, y: 0, w: 400, h: 300 };
  const pad = 40;
  const width = Math.ceil(box.w + pad * 2);
  const height = Math.ceil(box.h + pad * 2);
  const colors = Array.from(new Set(shapes.filter((s) => s.type === 'arrow').map((s) => s.color || '#1f2937')));
  const body = [...shapes].sort((a, b) => a.z - b.z).map((s) => shapeSvg(s, byId)).join('');
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="${width}" height="${height}" viewBox="${box.x - pad} ${box.y - pad} ${width} ${height}">`
    + `<defs>${colors.map(arrowMarker).join('')}</defs><rect x="${box.x - pad}" y="${box.y - pad}" width="${width}" height="${height}" fill="#ffffff"/>${body}</svg>`;
  return { svg, width, height };
}

const download = (blob: Blob, name: string) => {
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = name;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
};

const fileName = (title: string, ext: string) => `${(title || 'whiteboard').replace(/[^\w\- ]+/g, '').trim().slice(0, 80) || 'whiteboard'}.${ext}`;

export function exportSvg(shapes: Shape[], title: string) {
  download(new Blob([boardSvg(shapes).svg], { type: 'image/svg+xml' }), fileName(title, 'svg'));
}

export function exportPng(shapes: Shape[], title: string): Promise<void> {
  const { svg, width, height } = boardSvg(shapes);
  const scale = Math.min(2, 8000 / Math.max(width, height));
  return new Promise((resolve, reject) => {
    const img = new Image();
    img.onload = () => {
      const canvas = document.createElement('canvas');
      canvas.width = Math.max(1, Math.round(width * scale));
      canvas.height = Math.max(1, Math.round(height * scale));
      const ctx = canvas.getContext('2d');
      if (!ctx) { reject(new Error('This browser cannot make pictures')); return; }
      ctx.scale(scale, scale);
      ctx.drawImage(img, 0, 0, width, height);
      canvas.toBlob((blob) => {
        if (!blob) { reject(new Error('The picture could not be made')); return; }
        download(blob, fileName(title, 'png'));
        resolve();
      }, 'image/png');
    };
    img.onerror = () => reject(new Error('The picture could not be made'));
    img.src = `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`;
  });
}
