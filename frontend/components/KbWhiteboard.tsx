// kb-whiteboard (8478): Confluence-style whiteboards for the knowledge base.
// An infinite SVG canvas with sticky notes, text, boxes, ellipses, diamonds, connectors that stay attached, and a
// pen. Live with everyone on the page (KbWhiteboardLive), saved automatically. No extra drawing library.
import type React from 'react';
import { CSSProperties, KeyboardEvent as ReactKeyboardEvent, PointerEvent as ReactPointerEvent, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { rpc } from '@/lib/db';
import { toast } from '@/components/Toast';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonText } from '@/components/Skeleton';
import { initials } from '@/components/KbCoEdit';
import {
  BoardDoc, Box, LINE_COLORS, MAX_SHAPES, Point, STICKY_COLORS, Shape, ShapeType, TEMPLATES, TemplateKey, arrowEnds, arrowMarker,
  boundsOf, cleanDoc, exportPng, exportSvg, fontSizeOf, intersects, newShapeId, penPath, shapeAt, shapeSvg, templateShapes
} from '@/components/KbWhiteboardModel';
import { WhiteboardLive, useWhiteboardLive } from '@/components/KbWhiteboardLive';

type Tool = 'select' | 'hand' | 'sticky' | 'text' | 'rect' | 'ellipse' | 'diamond' | 'arrow' | 'pen';
type View = { x: number; y: number; z: number };
type Handle = 'nw' | 'ne' | 'sw' | 'se';

const TOOLS: { key: Tool; label: string; short: string; glyph: string }[] = [
  { key: 'select', label: 'Select and move', short: 'V', glyph: '↖' },
  { key: 'hand', label: 'Move the board', short: 'H', glyph: '✋' },
  { key: 'sticky', label: 'Sticky note', short: 'S', glyph: '▤' },
  { key: 'text', label: 'Text', short: 'T', glyph: 'T' },
  { key: 'rect', label: 'Box', short: 'R', glyph: '□' },
  { key: 'ellipse', label: 'Ellipse', short: 'O', glyph: '○' },
  { key: 'diamond', label: 'Diamond (decision)', short: 'D', glyph: '◇' },
  { key: 'arrow', label: 'Connector arrow', short: 'A', glyph: '→' },
  { key: 'pen', label: 'Pen', short: 'P', glyph: '✎' }
];
const SHORTCUTS: Record<string, Tool> = { v: 'select', h: 'hand', s: 'sticky', t: 'text', r: 'rect', o: 'ellipse', d: 'diamond', a: 'arrow', p: 'pen' };
const DEFAULT_SIZE: Partial<Record<ShapeType, [number, number]>> = {
  sticky: [180, 140], text: [220, 40], rect: [180, 100], ellipse: [180, 100], diamond: [180, 120]
};
const MIN_Z = 0.1;
const MAX_Z = 4;
const NUDGE = 10;
const clampZ = (z: number) => Math.min(MAX_Z, Math.max(MIN_Z, z));

const bar: CSSProperties = { display: 'flex', flexWrap: 'wrap', gap: 4, alignItems: 'center', padding: 6, borderBottom: '1px solid var(--border, #e5e7eb)', background: 'var(--surface, #fff)' };
const toolBtn = (on: boolean): CSSProperties => ({ minWidth: 34, height: 32, padding: '0 8px', fontSize: 15, background: on ? 'var(--accent-soft, #dbeafe)' : undefined, borderColor: on ? 'var(--accent, #2563eb)' : undefined });
const sep = <span aria-hidden="true" style={{ width: 1, height: 22, background: 'var(--border, #e5e7eb)', margin: '0 4px' }} />;

// ---------- loader ----------

export default function KbWhiteboard({ pageId, title, canEdit, onTaskAdded, onPageCreated }: {
  pageId: string; title: string; canEdit: boolean; onTaskAdded?: () => void; onPageCreated?: (id: string) => void;
}) {
  const [data, setData] = useState<{ doc: BoardDoc; version: number; can_edit: boolean } | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    setData(null);
    rpc<any>('docs', 'kb_whiteboard_get', { p_page: pageId })
      .then((res) => { setData({ doc: cleanDoc(res?.doc), version: Number(res?.version) || 0, can_edit: !!res?.can_edit }); setError(''); })
      .catch((err) => setError(err.message));
  }, [pageId]);
  if (error) return <ErrorNotice message={error} />;
  if (!data) return <div aria-busy="true"><SkeletonText lines={8} /></div>;
  return <Board key={pageId} pageId={pageId} title={title} initial={data.doc} version={data.version} canEdit={canEdit && data.can_edit}
    onTaskAdded={onTaskAdded} onPageCreated={onPageCreated} />;
}

// ---------- the board ----------

type Drag =
  | { kind: 'pan'; sx: number; sy: number; view: View }
  | { kind: 'move'; start: Point; orig: Shape[]; moved: boolean }
  | { kind: 'resize'; start: Point; orig: Shape; handle: Handle }
  | { kind: 'marquee'; start: Point; add: boolean; base: Set<string> }
  | { kind: 'create'; start: Point; type: ShapeType }
  | { kind: 'arrow'; start: Point; from: string | null }
  | { kind: 'pen'; points: Point[] };

function Board({ pageId, title, initial, version, canEdit, onTaskAdded, onPageCreated }: {
  pageId: string; title: string; initial: BoardDoc; version: number; canEdit: boolean; onTaskAdded?: () => void; onPageCreated?: (id: string) => void;
}) {
  const live = useWhiteboardLive({ pageId, initial, version, canEdit });
  const { shapes } = live;
  const byId = useMemo(() => new Map(shapes.map((s) => [s.id, s])), [shapes]);
  const [tool, setTool] = useState<Tool>(canEdit ? 'select' : 'hand');
  const [view, setView] = useState<View>({ x: -40, y: -40, z: 1 });
  const [selected, setSelected] = useState<Set<string>>(new Set());
  const [editing, setEditing] = useState<string | null>(null);
  const [draft, setDraft] = useState<{ box?: Box; line?: [Point, Point]; pen?: Point[]; marquee?: Box } | null>(null);
  const [full, setFull] = useState(false);
  const [busy, setBusy] = useState(false);
  const svgRef = useRef<SVGSVGElement>(null);
  const wrapRef = useRef<HTMLDivElement>(null);
  const drag = useRef<Drag | null>(null);
  const spaceDown = useRef(false);
  const fitted = useRef(false);

  const toWorld = useCallback((clientX: number, clientY: number): Point => {
    const r = svgRef.current?.getBoundingClientRect();
    return r ? [(clientX - r.left) / view.z + view.x, (clientY - r.top) / view.z + view.y] : [0, 0];
  }, [view]);

  const fit = useCallback(() => {
    const r = svgRef.current?.getBoundingClientRect();
    const box = boundsOf(shapes, byId);
    if (!r || !box) { setView({ x: -40, y: -40, z: 1 }); return; }
    const z = clampZ(Math.min((r.width - 80) / box.w, (r.height - 80) / box.h, 1.5));
    setView({ z, x: box.x - (r.width / z - box.w) / 2, y: box.y - (r.height / z - box.h) / 2 });
  }, [shapes, byId]);

  useEffect(() => { if (live.ready && !fitted.current) { fitted.current = true; fit(); } }, [live.ready, fit]);
  useEffect(() => { setSelected((cur) => { const next = new Set(Array.from(cur).filter((id) => byId.has(id))); return next.size === cur.size ? cur : next; }); }, [byId]);

  const zoomAt = useCallback((factor: number, cx?: number, cy?: number) => {
    setView((v) => {
      const r = svgRef.current?.getBoundingClientRect();
      const px = cx ?? (r ? r.width / 2 : 0);
      const py = cy ?? (r ? r.height / 2 : 0);
      const z = clampZ(v.z * factor);
      const wx = px / v.z + v.x;
      const wy = py / v.z + v.y;
      return { z, x: wx - px / z, y: wy - py / z };
    });
  }, []);

  // Wheel zooms around the pointer; shift+wheel or a trackpad sideways swipe moves the board
  useEffect(() => {
    const el = svgRef.current;
    if (!el) return undefined;
    const onWheel = (e: WheelEvent) => {
      e.preventDefault();
      const r = el.getBoundingClientRect();
      if (e.shiftKey || (!e.ctrlKey && Math.abs(e.deltaX) > Math.abs(e.deltaY))) {
        setView((v) => ({ ...v, x: v.x + (e.deltaX || e.deltaY) / v.z }));
        return;
      }
      zoomAt(Math.exp(-e.deltaY * (e.ctrlKey ? 0.01 : 0.0015)), e.clientX - r.left, e.clientY - r.top);
    };
    el.addEventListener('wheel', onWheel, { passive: false });
    return () => el.removeEventListener('wheel', onWheel);
  }, [zoomAt]);

  const maxZ = () => shapes.reduce((m, s) => Math.max(m, s.z), 0);
  const roomFor = (n: number) => {
    if (shapes.length + n <= MAX_SHAPES) return true;
    toast.error('This whiteboard is full', { detail: `A whiteboard can hold up to ${MAX_SHAPES.toLocaleString()} shapes.` });
    return false;
  };

  const addShape = (s: Omit<Shape, 'id' | 'z'>, edit = false) => {
    if (!roomFor(1)) return null;
    const shape: Shape = { ...s, id: newShapeId(), z: maxZ() + 1 };
    live.stopCapturing();
    live.change((m) => m.set(shape.id, shape));
    setSelected(new Set([shape.id]));
    if (edit) setEditing(shape.id);
    return shape;
  };

  const patch = (id: string, fields: Partial<Shape>) => live.change((m) => { const s = m.get(id); if (s) m.set(id, { ...s, ...fields }); });

  // ---------- actions on the selection ----------

  const selShapes = () => shapes.filter((s) => selected.has(s.id));

  const removeSelected = () => {
    if (!selected.size) return;
    live.stopCapturing();
    live.change((m) => {
      const gone = new Set(selected);
      shapes.forEach((s) => { if (s.type === 'arrow' && ((s.from && gone.has(s.from)) || (s.to && gone.has(s.to)))) gone.add(s.id); });
      gone.forEach((id) => m.delete(id));
    });
    setSelected(new Set());
  };

  const duplicate = () => {
    const picked = selShapes();
    if (!picked.length || !roomFor(picked.length)) return;
    const ids = new Map(picked.map((s) => [s.id, newShapeId()]));
    let z = maxZ();
    const copies: Shape[] = picked
      .filter((s) => s.type !== 'arrow' || (!s.from && !s.to) || ((!s.from || ids.has(s.from)) && (!s.to || ids.has(s.to))))
      .map((s) => ({
        ...s, id: ids.get(s.id)!, z: (z += 1), x: s.x + 24, y: s.y + 24,
        from: s.from ? ids.get(s.from) || null : s.from, to: s.to ? ids.get(s.to) || null : s.to,
        points: s.type === 'arrow' && s.points ? s.points.map(([px, py]) => [px + 24, py + 24] as Point) : s.points
      }));
    live.stopCapturing();
    live.change((m) => copies.forEach((c) => m.set(c.id, c)));
    setSelected(new Set(copies.map((c) => c.id)));
  };

  const reorder = (front: boolean) => {
    const picked = selShapes().sort((a, b) => a.z - b.z);
    if (!picked.length) return;
    let z = front ? maxZ() : shapes.reduce((m, s) => Math.min(m, s.z), 0) - picked.length;
    live.stopCapturing();
    live.change((m) => picked.forEach((s) => m.set(s.id, { ...s, z: (z += 1) })));
  };

  const recolor = (color: string) => {
    live.stopCapturing();
    live.change((m) => selShapes().forEach((s) => m.set(s.id, { ...s, color })));
  };

  const nudge = (dx: number, dy: number) => {
    live.change((m) => selShapes().forEach((s) => m.set(s.id, {
      ...s, x: s.x + dx, y: s.y + dy, points: s.type === 'arrow' && s.points ? s.points.map(([px, py]) => [px + dx, py + dy] as Point) : s.points
    })));
  };

  const stickies = () => {
    const picked = selShapes().filter((s) => s.type === 'sticky' && (s.text || '').trim());
    return picked.length ? picked : [];
  };

  const makeTasks = async () => {
    const notes = stickies();
    if (!notes.length) { toast.info('Select one or more sticky notes with text first'); return; }
    setBusy(true);
    let made = 0;
    try {
      for (const note of notes.slice(0, 50)) {
        await rpc('docs', 'kb_task_save', { p_page: pageId, p_task: null, p_title: (note.text || '').trim().replace(/\s+/g, ' ').slice(0, 300), p_assignee: null, p_due: null });
        made += 1;
      }
      toast.success(made === 1 ? 'Task added to this whiteboard' : `${made} tasks added to this whiteboard`);
      onTaskAdded?.();
    } catch (err: any) {
      toast.error(made ? `${made} tasks added, then it stopped` : 'Task not added', { detail: err.message });
      if (made) onTaskAdded?.();
    } finally {
      setBusy(false);
    }
  };

  const makePage = async () => {
    const picked = stickies();
    const notes = picked.length ? picked : shapes.filter((s) => s.type === 'sticky' && (s.text || '').trim());
    if (!notes.length) { toast.info('There are no sticky notes with text on this board'); return; }
    const esc = (t: string) => t.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
    const ordered = [...notes].sort((a, b) => a.y - b.y || a.x - b.x);
    const body = `<p>Notes from the whiteboard “${esc(title)}”.</p><ul>${ordered.map((n) => `<li>${esc((n.text || '').trim()).replace(/\n/g, '<br>')}</li>`).join('')}</ul>`;
    setBusy(true);
    try {
      const saved = await rpc<{ id: string }>('docs', 'kb_save', { p_page: null, p_data: { title: `Notes from ${title}`.slice(0, 200), icon: '', body_html: body, parent_id: pageId, roles: [] } });
      toast.success('Page made from sticky notes', { detail: `${notes.length} notes`, action: onPageCreated ? { label: 'Open', onClick: () => onPageCreated(saved.id) } : undefined });
    } catch (err: any) {
      toast.error('Page not made', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };

  const doExport = async (kind: 'png' | 'svg') => {
    // a selection exports on its own; arrows attached to unselected shapes keep their saved end points
    const withEnds = selected.size ? selShapes() : shapes;
    if (!withEnds.length) { toast.info('The whiteboard is empty'); return; }
    try {
      if (kind === 'svg') exportSvg(withEnds, title); else await exportPng(withEnds, title);
    } catch (err: any) {
      toast.error('Not exported', { detail: err.message });
    }
  };

  const applyTemplate = (key: TemplateKey) => {
    const list = templateShapes(key);
    if (!list.length || !roomFor(list.length)) return;
    const box = boundsOf(shapes, byId);
    const dx = box ? box.x + box.w + 120 : 0;
    const base = maxZ();
    live.stopCapturing();
    live.change((m) => list.forEach((s) => m.set(s.id, { ...s, x: s.x + dx, z: s.z + base })));
    setTimeout(fit, 50);
  };

  // ---------- pointer ----------

  const onPointerDown = (e: ReactPointerEvent<SVGSVGElement>) => {
    if (editing) setEditing(null);
    wrapRef.current?.focus({ preventScroll: true });
    const p = toWorld(e.clientX, e.clientY);
    const target = e.target as Element;
    const handle = target.closest('[data-handle]')?.getAttribute('data-handle') as Handle | null;
    const hitId = target.closest('[data-id]')?.getAttribute('data-id') || null;
    (e.currentTarget as Element).setPointerCapture(e.pointerId);

    if (e.button === 1 || tool === 'hand' || spaceDown.current || !canEdit) {
      drag.current = { kind: 'pan', sx: e.clientX, sy: e.clientY, view };
      return;
    }
    if (tool === 'select') {
      if (handle && selected.size === 1) {
        const s = byId.get(Array.from(selected)[0]);
        if (s && s.type !== 'arrow') { live.stopCapturing(); drag.current = { kind: 'resize', start: p, orig: s, handle }; return; }
      }
      if (hitId) {
        let next = selected;
        if (e.shiftKey) { next = new Set(selected); if (next.has(hitId)) next.delete(hitId); else next.add(hitId); }
        else if (!selected.has(hitId)) next = new Set([hitId]);
        setSelected(next);
        live.stopCapturing();
        drag.current = { kind: 'move', start: p, orig: shapes.filter((s) => next.has(s.id)), moved: false };
        return;
      }
      drag.current = { kind: 'marquee', start: p, add: e.shiftKey, base: e.shiftKey ? new Set(selected) : new Set() };
      if (!e.shiftKey) setSelected(new Set());
      return;
    }
    if (tool === 'arrow') {
      const from = shapeAt(shapes, p);
      drag.current = { kind: 'arrow', start: from ? [from.x + from.w / 2, from.y + from.h / 2] : p, from: from?.id || null };
      return;
    }
    if (tool === 'pen') { drag.current = { kind: 'pen', points: [p] }; setDraft({ pen: [p] }); return; }
    drag.current = { kind: 'create', start: p, type: tool };
  };

  const onPointerMove = (e: ReactPointerEvent<SVGSVGElement>) => {
    const p = toWorld(e.clientX, e.clientY);
    live.cursor(p[0], p[1]);
    const d = drag.current;
    if (!d) return;
    if (d.kind === 'pan') {
      setView({ ...d.view, x: d.view.x - (e.clientX - d.sx) / d.view.z, y: d.view.y - (e.clientY - d.sy) / d.view.z });
    } else if (d.kind === 'move') {
      const dx = p[0] - d.start[0];
      const dy = p[1] - d.start[1];
      if (!d.moved && Math.hypot(dx, dy) * view.z < 3) return;
      d.moved = true;
      live.change((m) => d.orig.forEach((s) => m.set(s.id, {
        ...(m.get(s.id) || s), x: s.x + dx, y: s.y + dy,
        points: s.type === 'arrow' && s.points ? s.points.map(([px, py]) => [px + dx, py + dy] as Point) : (m.get(s.id) || s).points
      })));
    } else if (d.kind === 'resize') {
      const o = d.orig;
      let x1 = o.x; let y1 = o.y; let x2 = o.x + o.w; let y2 = o.y + o.h;
      if (d.handle.includes('w')) x1 = Math.min(p[0], x2 - 10); else x2 = Math.max(p[0], x1 + 10);
      if (d.handle.includes('n')) y1 = Math.min(p[1], y2 - 10); else y2 = Math.max(p[1], y1 + 10);
      const w = x2 - x1;
      const h = y2 - y1;
      patch(o.id, { x: x1, y: y1, w, h, points: o.type === 'pen' && o.points ? o.points.map(([px, py]) => [px * (w / o.w), py * (h / o.h)] as Point) : o.points });
    } else if (d.kind === 'marquee') {
      const box = { x: Math.min(d.start[0], p[0]), y: Math.min(d.start[1], p[1]), w: Math.abs(p[0] - d.start[0]), h: Math.abs(p[1] - d.start[1]) };
      setDraft({ marquee: box });
      const next = new Set(d.base);
      shapes.forEach((s) => { const b = s.type === 'arrow' ? boundsOf([s], byId) : s; if (b && intersects(box, b)) next.add(s.id); });
      setSelected(next);
    } else if (d.kind === 'create') {
      setDraft({ box: { x: Math.min(d.start[0], p[0]), y: Math.min(d.start[1], p[1]), w: Math.abs(p[0] - d.start[0]), h: Math.abs(p[1] - d.start[1]) } });
    } else if (d.kind === 'arrow') {
      setDraft({ line: [d.start, p] });
    } else if (d.kind === 'pen') {
      const last = d.points[d.points.length - 1];
      if (Math.hypot(p[0] - last[0], p[1] - last[1]) * view.z >= 2 && d.points.length < 4000) { d.points.push(p); setDraft({ pen: [...d.points] }); }
    }
  };

  const onPointerUp = (e: ReactPointerEvent<SVGSVGElement>) => {
    const d = drag.current;
    drag.current = null;
    setDraft(null);
    if (!d) return;
    const p = toWorld(e.clientX, e.clientY);
    if (d.kind === 'move' && !d.moved && !e.shiftKey && d.orig.length > 1) {
      const hit = shapeAt(shapes, p);
      if (hit) setSelected(new Set([hit.id]));
    }
    if (d.kind === 'create') {
      const [dw, dh] = DEFAULT_SIZE[d.type] || [160, 100];
      const big = Math.abs(p[0] - d.start[0]) > 12 && Math.abs(p[1] - d.start[1]) > 12;
      const box = big
        ? { x: Math.min(d.start[0], p[0]), y: Math.min(d.start[1], p[1]), w: Math.abs(p[0] - d.start[0]), h: Math.abs(p[1] - d.start[1]) }
        : { x: d.start[0] - dw / 2, y: d.start[1] - dh / 2, w: dw, h: dh };
      const textual = d.type === 'sticky' || d.type === 'text';
      addShape({
        type: d.type, ...box, text: '',
        color: d.type === 'sticky' ? STICKY_COLORS[0].value : d.type === 'text' ? undefined : LINE_COLORS[0].value,
        fill: d.type === 'rect' || d.type === 'ellipse' || d.type === 'diamond' ? '#ffffff' : undefined
      }, textual);
      setTool('select');
    } else if (d.kind === 'arrow') {
      const to = shapeAt(shapes, p);
      const toId = to && to.id !== d.from ? to.id : null;
      if (!toId && Math.hypot(p[0] - d.start[0], p[1] - d.start[1]) < 10) return;
      addShape({ type: 'arrow', x: 0, y: 0, w: 1, h: 1, color: LINE_COLORS[0].value, from: d.from, to: toId, points: [d.start, p] });
    } else if (d.kind === 'pen' && d.points.length > 1) {
      const xs = d.points.map((q) => q[0]);
      const ys = d.points.map((q) => q[1]);
      const x = Math.min(...xs); const y = Math.min(...ys);
      addShape({ type: 'pen', x, y, w: Math.max(1, Math.max(...xs) - x), h: Math.max(1, Math.max(...ys) - y), color: LINE_COLORS[0].value, points: d.points.map(([px, py]) => [px - x, py - y] as Point) });
    }
  };

  const onDoubleClick = (e: React.MouseEvent<SVGSVGElement>) => {
    if (!canEdit) return;
    // pointer capture makes the svg the event target, so find the shape by position
    const s = shapeAt(shapes, toWorld(e.clientX, e.clientY));
    if (s && s.type !== 'arrow' && s.type !== 'pen') { setSelected(new Set([s.id])); setEditing(s.id); return; }
    if (!s) {
      const p = toWorld(e.clientX, e.clientY);
      addShape({ type: 'sticky', x: p[0] - 90, y: p[1] - 70, w: 180, h: 140, text: '', color: STICKY_COLORS[0].value }, true);
    }
  };

  // ---------- keyboard ----------

  const onKeyDown = (e: ReactKeyboardEvent<HTMLDivElement>) => {
    if (editing || (e.target as HTMLElement).tagName === 'TEXTAREA' || (e.target as HTMLElement).tagName === 'INPUT') return;
    if ((e.target as HTMLElement).tagName === 'BUTTON' && (e.key === 'Enter' || e.key === ' ')) return;
    const mod = e.ctrlKey || e.metaKey;
    const k = e.key.toLowerCase();
    if (e.key === ' ') { spaceDown.current = true; e.preventDefault(); return; }
    if (mod && k === 'z') { e.preventDefault(); if (e.shiftKey) live.redo(); else live.undo(); return; }
    if (mod && k === 'y') { e.preventDefault(); live.redo(); return; }
    if (mod && k === 'a') { e.preventDefault(); setSelected(new Set(shapes.map((s) => s.id))); return; }
    if (mod && k === 'd') { e.preventDefault(); if (canEdit) duplicate(); return; }
    if (mod && k === 's') { e.preventDefault(); live.save(); return; }
    if (mod) return;
    if (e.key === 'Escape') { setSelected(new Set()); setTool(canEdit ? 'select' : 'hand'); return; }
    if (e.key === '+' || e.key === '=') { zoomAt(1.2); return; }
    if (e.key === '-') { zoomAt(1 / 1.2); return; }
    if (e.key === '!' || (e.shiftKey && e.key === '1')) { fit(); return; }
    if (!canEdit) return;
    if (e.key === 'Delete' || e.key === 'Backspace') { e.preventDefault(); removeSelected(); return; }
    if (e.key === 'Enter' && selected.size === 1) {
      const s = byId.get(Array.from(selected)[0]);
      if (s && s.type !== 'arrow' && s.type !== 'pen') { e.preventDefault(); setEditing(s.id); }
      return;
    }
    if (e.key === ']') { reorder(true); return; }
    if (e.key === '[') { reorder(false); return; }
    const arrows: Record<string, Point> = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] };
    if (arrows[e.key] && selected.size) {
      e.preventDefault();
      const step = e.shiftKey ? NUDGE * 5 : NUDGE;
      nudge(arrows[e.key][0] * step, arrows[e.key][1] * step);
      return;
    }
    if (SHORTCUTS[k] && !e.altKey) setTool(SHORTCUTS[k]);
  };
  const onKeyUp = (e: ReactKeyboardEvent<HTMLDivElement>) => { if (e.key === ' ') spaceDown.current = false; };

  // ---------- render ----------

  const arrowColors = Array.from(new Set(shapes.filter((s) => s.type === 'arrow').map((s) => s.color || '#1f2937')));
  const single = selected.size === 1 ? byId.get(Array.from(selected)[0]) : undefined;
  const selStickies = shapes.filter((s) => selected.has(s.id) && s.type === 'sticky').length;
  const palette = single?.type === 'sticky' || (selected.size > 0 && selStickies === selected.size) ? STICKY_COLORS : LINE_COLORS;
  const editShape = editing ? byId.get(editing) : undefined;
  const hs = 8 / view.z;
  const status = !canEdit ? 'View only' : live.saveState === 'saved' ? 'All changes saved' : live.saveState === 'saving' ? 'Saving…'
    : live.saveState === 'waiting' ? 'Unsaved changes' : live.saveState === 'conflict' ? 'Changed elsewhere' : 'Not saved';

  return (
    <div ref={wrapRef} tabIndex={0} role="application" aria-roledescription="whiteboard" aria-label={`Whiteboard ${title}. ${shapes.length} shapes. Press V to select, S for a sticky note, arrow keys move the selection.`}
      onKeyDown={onKeyDown} onKeyUp={onKeyUp}
      style={{ border: '1px solid var(--border, #e5e7eb)', borderRadius: 8, overflow: 'hidden', display: 'flex', flexDirection: 'column', outline: 'none',
        ...(full ? { position: 'fixed', inset: 0, zIndex: 1000, borderRadius: 0, background: 'var(--surface, #fff)' } : { height: 'min(72vh, 760px)', minHeight: 420 }) }}>
      <div role="toolbar" aria-label="Whiteboard tools" style={bar}>
        {canEdit && TOOLS.map((t) => (
          <button key={t.key} type="button" className="small" style={toolBtn(tool === t.key)} aria-pressed={tool === t.key}
            aria-label={`${t.label} (${t.short})`} title={`${t.label} (${t.short})`} onClick={() => setTool(t.key)}><span aria-hidden="true">{t.glyph}</span></button>
        ))}
        {!canEdit && <span className="muted" style={{ fontSize: 13, padding: '0 6px' }}>View only: drag to move around, scroll to zoom.</span>}
        {canEdit && <>{sep}
          <button type="button" className="small" aria-label="Undo (Ctrl+Z)" title="Undo (Ctrl+Z)" disabled={!live.canUndo()} onClick={() => live.undo()}>↶</button>
          <button type="button" className="small" aria-label="Redo (Ctrl+Shift+Z)" title="Redo (Ctrl+Shift+Z)" disabled={!live.canRedo()} onClick={() => live.redo()}>↷</button>
        </>}
        {sep}
        <button type="button" className="small" aria-label="Zoom out (-)" title="Zoom out (-)" onClick={() => zoomAt(1 / 1.2)}>−</button>
        <button type="button" className="small" aria-label="Reset zoom to 100%" title="Reset zoom" onClick={() => zoomAt(1 / view.z)} style={{ minWidth: 54 }}>{Math.round(view.z * 100)}%</button>
        <button type="button" className="small" aria-label="Zoom in (+)" title="Zoom in (+)" onClick={() => zoomAt(1.2)}>+</button>
        <button type="button" className="small" aria-label="Fit to content (Shift+1)" title="Fit to content (Shift+1)" onClick={fit}>Fit</button>
        <button type="button" className="small" aria-pressed={full} onClick={() => { setFull(!full); setTimeout(fit, 50); }}>{full ? 'Exit full screen' : 'Full screen'}</button>
        {sep}
        <button type="button" className="small" onClick={() => doExport('png')} title={selected.size ? 'Export the selection as PNG' : 'Export the board as PNG'}>PNG</button>
        <button type="button" className="small" onClick={() => doExport('svg')} title={selected.size ? 'Export the selection as SVG' : 'Export the board as SVG'}>SVG</button>
        <span style={{ flex: 1 }} />
        <BoardPeople live={live} />
        <span className="muted" role="status" aria-live="polite" style={{ fontSize: 12, padding: '0 6px' }}>{status}{!live.connected && live.ready ? ' · working alone' : ''}</span>
      </div>

      {canEdit && selected.size > 0 && (
        <div role="toolbar" aria-label="Selected shapes" style={{ ...bar, background: 'var(--surface-2, #f8fafc)' }}>
          <span className="muted" style={{ fontSize: 12, marginRight: 4 }}>{selected.size} selected</span>
          {palette.map((c) => (
            <button key={c.value} type="button" className="small" aria-label={`Colour ${c.name}`} title={c.name} onClick={() => recolor(c.value)}
              style={{ width: 26, height: 26, minWidth: 26, padding: 0, borderRadius: '50%', background: c.value, border: single?.color === c.value ? '2px solid #111827' : '1px solid rgba(0,0,0,0.2)' }} />
          ))}
          {sep}
          <button type="button" className="small" onClick={duplicate} title="Duplicate (Ctrl+D)">Duplicate</button>
          <button type="button" className="small" onClick={() => reorder(true)} title="Bring to front (])">To front</button>
          <button type="button" className="small" onClick={() => reorder(false)} title="Send to back ([)">To back</button>
          <button type="button" className="small danger" onClick={removeSelected} title="Delete (Delete key)">Delete</button>
          {selStickies > 0 && <>{sep}
            <button type="button" className="small" disabled={busy} onClick={makeTasks}>Turn into {selStickies === 1 ? 'a task' : 'tasks'}</button>
            <button type="button" className="small" disabled={busy} onClick={makePage}>Turn into a page</button>
          </>}
        </div>
      )}

      {live.conflict && (
        <div role="alert" style={{ ...bar, background: '#fffbeb' }}>
          <span style={{ fontSize: 13 }}>{live.conflict.changed_by} saved this whiteboard from somewhere else (version {live.conflict.version}).</span>
          <button type="button" className="small" onClick={() => live.replaceAll(live.conflict!.doc.shapes, live.conflict!.version)}>Load their version</button>
          <button type="button" className="small primary" onClick={() => live.save(true)}>Keep mine</button>
        </div>
      )}
      {live.saveState === 'error' && live.saveError && <div role="alert" style={{ ...bar, background: '#fef2f2', fontSize: 13 }}>Not saved: {live.saveError} <button type="button" className="small" onClick={() => live.save(true)}>Try again</button></div>}

      <div style={{ position: 'relative', flex: 1, minHeight: 0, background: '#fbfbfd' }}>
        {!live.ready && <div style={{ position: 'absolute', inset: 0, display: 'grid', placeItems: 'center' }} aria-busy="true"><span className="muted">Opening the whiteboard…</span></div>}
        <svg ref={svgRef} width="100%" height="100%" style={{ display: 'block', touchAction: 'none', userSelect: 'none',
          cursor: tool === 'hand' || !canEdit ? 'grab' : tool === 'select' ? 'default' : 'crosshair' }}
          onPointerDown={onPointerDown} onPointerMove={onPointerMove} onPointerUp={onPointerUp} onPointerCancel={onPointerUp}
          onPointerLeave={() => live.cursor(null, null)} onDoubleClick={onDoubleClick} aria-hidden="true">
          <defs>
            <pattern id={`wb-grid-${pageId}`} width={24 * view.z} height={24 * view.z} patternUnits="userSpaceOnUse"
              x={-view.x * view.z} y={-view.y * view.z}>
              <circle cx={1} cy={1} r={1} fill="#d4d4d8" />
            </pattern>
          </defs>
          {view.z > 0.3 && <rect width="100%" height="100%" fill={`url(#wb-grid-${pageId})`} />}
          <g transform={`scale(${view.z}) translate(${-view.x} ${-view.y})`}>
            <defs dangerouslySetInnerHTML={{ __html: arrowColors.map(arrowMarker).join('') }} />
            {shapes.map((s) => s.type === 'arrow' ? (
              <g key={s.id} data-id={s.id}>
                <g dangerouslySetInnerHTML={{ __html: shapeSvg(s, byId) }} />
                {(() => { const [a, b] = arrowEnds(s, byId); return <line x1={a[0]} y1={a[1]} x2={b[0]} y2={b[1]} stroke="transparent" strokeWidth={14 / view.z} style={{ cursor: canEdit ? 'move' : undefined }} />; })()}
              </g>
            ) : (
              <g key={s.id} data-id={s.id} style={{ cursor: canEdit && tool === 'select' ? 'move' : undefined }} opacity={editing === s.id ? 0.35 : 1}>
                <rect x={s.x} y={s.y} width={s.w} height={s.h} fill="transparent" />
                <g dangerouslySetInnerHTML={{ __html: shapeSvg(s, byId) }} />
              </g>
            ))}
            {/* selection */}
            {shapes.filter((s) => selected.has(s.id)).map((s) => {
              if (s.type === 'arrow') {
                const [a, b] = arrowEnds(s, byId);
                return <line key={`sel-${s.id}`} x1={a[0]} y1={a[1]} x2={b[0]} y2={b[1]} stroke="#2563eb" strokeWidth={4 / view.z} strokeOpacity={0.35} pointerEvents="none" />;
              }
              return <rect key={`sel-${s.id}`} x={s.x - 3 / view.z} y={s.y - 3 / view.z} width={s.w + 6 / view.z} height={s.h + 6 / view.z} fill="none" stroke="#2563eb" strokeWidth={1.5 / view.z} strokeDasharray={`${4 / view.z} ${3 / view.z}`} pointerEvents="none" />;
            })}
            {canEdit && single && single.type !== 'arrow' && !editing && (['nw', 'ne', 'sw', 'se'] as Handle[]).map((h) => (
              <rect key={h} data-handle={h} x={(h.includes('w') ? single.x : single.x + single.w) - hs / 2} y={(h.includes('n') ? single.y : single.y + single.h) - hs / 2}
                width={hs} height={hs} fill="#fff" stroke="#2563eb" strokeWidth={1.5 / view.z} style={{ cursor: h === 'nw' || h === 'se' ? 'nwse-resize' : 'nesw-resize' }} />
            ))}
            {/* drafts */}
            {draft?.marquee && <rect x={draft.marquee.x} y={draft.marquee.y} width={draft.marquee.w} height={draft.marquee.h} fill="rgba(37,99,235,0.08)" stroke="#2563eb" strokeWidth={1 / view.z} pointerEvents="none" />}
            {draft?.box && <rect x={draft.box.x} y={draft.box.y} width={draft.box.w} height={draft.box.h} fill="none" stroke="#2563eb" strokeDasharray={`${5 / view.z}`} strokeWidth={1.5 / view.z} pointerEvents="none" />}
            {draft?.line && <line x1={draft.line[0][0]} y1={draft.line[0][1]} x2={draft.line[1][0]} y2={draft.line[1][1]} stroke="#2563eb" strokeWidth={2 / view.z} pointerEvents="none" />}
            {draft?.pen && <path d={penPath(draft.pen)} fill="none" stroke="#1f2937" strokeWidth={3} strokeLinecap="round" strokeLinejoin="round" pointerEvents="none" />}
            {/* other people's pointers */}
            {live.cursors.map((c) => (
              <g key={c.key} transform={`translate(${c.x} ${c.y}) scale(${1 / view.z})`} pointerEvents="none">
                <path d="M0 0 L0 16 L4.5 12 L8 19 L10.5 18 L7 11 L13 11 Z" fill={c.color} stroke="#fff" strokeWidth={1} />
                <rect x={14} y={14} rx={3} width={Math.min(160, c.name.length * 7 + 12)} height={18} fill={c.color} />
                <text x={20} y={27} fontSize={11} fill="#fff" fontFamily="system-ui, sans-serif">{c.name}</text>
              </g>
            ))}
          </g>
        </svg>

        {editShape && (
          <textarea autoFocus aria-label="Shape text" defaultValue={editShape.text || ''} maxLength={5000}
            onBlur={(e) => { const text = e.target.value; if (text !== (editShape.text || '')) { live.stopCapturing(); patch(editShape.id, { text }); } setEditing(null); wrapRef.current?.focus({ preventScroll: true }); }}
            onKeyDown={(e) => { if (e.key === 'Escape' || (e.key === 'Enter' && (e.ctrlKey || e.metaKey))) { e.preventDefault(); (e.target as HTMLTextAreaElement).blur(); } e.stopPropagation(); }}
            style={{
              position: 'absolute', left: (editShape.x - view.x) * view.z, top: (editShape.y - view.y) * view.z,
              width: editShape.w * view.z, height: Math.max(editShape.h, 40) * view.z, fontSize: fontSizeOf(editShape) * view.z,
              fontFamily: 'inherit', padding: (editShape.type === 'text' ? 2 : 10) * view.z, resize: 'none', border: '2px solid #2563eb',
              borderRadius: 4, background: editShape.type === 'sticky' ? editShape.color : '#fff', lineHeight: 1.3, boxSizing: 'border-box', zIndex: 2
            }} />
        )}

        {live.ready && canEdit && shapes.length === 0 && (
          <div style={{ position: 'absolute', left: '50%', top: '50%', transform: 'translate(-50%, -50%)', textAlign: 'center', background: 'var(--surface, #fff)', padding: 20, borderRadius: 10, boxShadow: '0 4px 20px rgba(0,0,0,0.08)', maxWidth: 520 }}>
            <strong>Start from a template</strong>
            <p className="muted" style={{ margin: '4px 0 12px', fontSize: 13 }}>Or pick a tool above. Double-click anywhere to add a sticky note.</p>
            <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6, justifyContent: 'center' }}>
              {TEMPLATES.filter((t) => t.key !== 'blank').map((t) => <button key={t.key} type="button" className="small" title={t.line} onClick={() => applyTemplate(t.key)}>{t.name}</button>)}
            </div>
          </div>
        )}
      </div>
    </div>
  );
}

function BoardPeople({ live }: { live: WhiteboardLive }) {
  const unique = new Map<string, { name: string; color: string; editing: boolean }>();
  live.people.forEach((p) => { if (!unique.has(p.user_id) || p.editing) unique.set(p.user_id, p); });
  const list = Array.from(unique.values());
  if (list.length < 2) return null;
  return (
    <span aria-label={`${list.length} people on this whiteboard`} style={{ display: 'inline-flex', paddingLeft: 6 }}>
      {list.slice(0, 6).map((p, i) => (
        <span key={i} title={`${p.name} · ${p.editing ? 'can edit' : 'viewing'}`} style={{ width: 24, height: 24, borderRadius: '50%', background: p.color, color: '#fff', fontSize: 10, fontWeight: 700,
          display: 'inline-flex', alignItems: 'center', justifyContent: 'center', border: '2px solid var(--surface, #fff)', marginLeft: -6 }}>{initials(p.name)}</span>
      ))}
    </span>
  );
}

// ---------- create a whiteboard (from the New page flow) ----------

export function KbWhiteboardNew({ parentId, onCreated }: { parentId: string | null; onCreated: (id: string) => void }) {
  const [title, setTitle] = useState('');
  const [template, setTemplate] = useState<TemplateKey>('blank');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const create = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!title.trim()) { setError('Give the whiteboard a name'); return; }
    setBusy(true);
    try {
      const res = await rpc<{ id: string }>('docs', 'kb_whiteboard_create', {
        p_data: { title: title.trim().slice(0, 200), icon: '', parent_id: parentId, roles: [] }, p_doc: { shapes: templateShapes(template) }
      });
      toast.success('Whiteboard made', { detail: title.trim() });
      onCreated(res.id);
    } catch (err: any) {
      setError(err.message);
    } finally {
      setBusy(false);
    }
  };
  return (
    <form className="card stack" onSubmit={create} aria-labelledby="kb-wb-new">
      <h3 id="kb-wb-new" style={{ margin: 0 }}>Or make a whiteboard</h3>
      <p className="muted" style={{ margin: 0 }}>A board for sticky notes, boxes and arrows that everyone on the page can draw on together.</p>
      <label>Name<input value={title} maxLength={200} onChange={(e) => setTitle(e.target.value)} placeholder="Team retrospective" /></label>
      <fieldset style={{ border: 0, padding: 0, margin: 0 }}>
        <legend style={{ fontSize: 13, marginBottom: 6 }}>Start from</legend>
        <div style={{ display: 'flex', flexWrap: 'wrap', gap: 8 }}>
          {TEMPLATES.map((t) => (
            <label key={t.key} style={{ display: 'flex', gap: 6, alignItems: 'flex-start', border: `1px solid ${template === t.key ? 'var(--accent, #2563eb)' : 'var(--border, #e5e7eb)'}`, borderRadius: 8, padding: '8px 10px', cursor: 'pointer', minWidth: 150 }}>
              <input type="radio" name="kb-wb-template" value={t.key} checked={template === t.key} onChange={() => setTemplate(t.key)} />
              <span><strong style={{ display: 'block', fontSize: 13 }}>{t.name}</strong><span className="muted" style={{ fontSize: 12 }}>{t.line}</span></span>
            </label>
          ))}
        </div>
      </fieldset>
      <ErrorNotice message={error} />
      <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Making…' : 'Make whiteboard'}</button></div>
    </form>
  );
}
