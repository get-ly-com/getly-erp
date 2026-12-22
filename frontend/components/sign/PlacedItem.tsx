import { CSSProperties, KeyboardEvent, PointerEvent, ReactNode, useRef } from 'react';
import { type Box, keepOnPage, resizeBox } from '@/lib/signLayout';
import s from '@/styles/sign.module.css';

// One thing on a page that can be dragged (also to another page), resized from its corner, or moved with the arrow keys.

const STEP = 0.005;

export default function PlacedItem<T extends Box>({ item, selected, label, className, style, resize = 'both', locate, onSelect, onChange, onRemove, children }: {
  item: T; selected: boolean; label: string; className: string; style?: CSSProperties; resize?: 'both' | 'width';
  locate: (clientX: number, clientY: number) => { page: number; x: number; y: number } | null;
  onSelect: () => void; onChange: (next: T) => void; onRemove: () => void; children: ReactNode;
}) {
  // How far inside the item the pointer took hold, as fractions of the page
  const hold = useRef<{ dx: number; dy: number } | null>(null);

  const down = (event: PointerEvent<HTMLElement>) => {
    if (event.button !== 0) return;
    const at = locate(event.clientX, event.clientY);
    if (!at) return;
    event.currentTarget.setPointerCapture(event.pointerId);
    hold.current = { dx: at.x - item.x, dy: at.y - item.y };
    onSelect();
  };
  const move = (event: PointerEvent<HTMLElement>) => {
    const at = hold.current && locate(event.clientX, event.clientY);
    if (!at || !hold.current) return;
    onChange(keepOnPage({ ...item, page: at.page, x: at.x - hold.current.dx, y: at.y - hold.current.dy }));
  };
  const up = () => { hold.current = null; };
  const size = (event: PointerEvent<HTMLElement>) => {
    const at = hold.current && locate(event.clientX, event.clientY);
    if (!at || at.page !== item.page) return;
    const next = resizeBox(item, at.x - item.x, at.y - item.y);
    onChange(resize === 'width' ? { ...next, h: item.h } : next);
  };
  const key = (event: KeyboardEvent) => {
    const by: Record<string, [number, number]> = { ArrowLeft: [-STEP, 0], ArrowRight: [STEP, 0], ArrowUp: [0, -STEP], ArrowDown: [0, STEP] };
    if (event.key === 'Delete' || event.key === 'Backspace') { event.preventDefault(); onRemove(); return; }
    if (event.key === 'Enter' || event.key === ' ') { event.preventDefault(); onSelect(); return; }
    const step = by[event.key];
    if (!step) return;
    event.preventDefault();
    const times = event.shiftKey ? 5 : 1;
    onChange(event.altKey ? resizeBox(item, item.w + step[0] * times, item.h + step[1] * times) : keepOnPage({ ...item, x: item.x + step[0] * times, y: item.y + step[1] * times }));
  };

  const pct = (value: number) => `${value * 100}%`;
  return (
    <>
      <div role="button" tabIndex={0} aria-label={`${label}. Arrow keys move it, Alt and arrow keys resize it, Delete removes it.`} aria-pressed={selected}
        className={`${className} ${selected ? s.itemOn : ''}`} onPointerDown={down} onPointerMove={move} onPointerUp={up} onPointerCancel={up} onKeyDown={key} onFocus={onSelect}
        style={{ left: pct(item.x), top: pct(item.y), width: pct(item.w), ...(resize === 'both' ? { height: pct(item.h) } : {}), ...style }}>
        {children}
      </div>
      {selected && (
        <span className={s.grab} aria-hidden="true" onPointerDown={(e) => { e.currentTarget.setPointerCapture(e.pointerId); hold.current = { dx: 0, dy: 0 }; }}
          onPointerMove={size} onPointerUp={up} onPointerCancel={up}
          style={{ left: `calc(${pct(item.x + item.w)} - 7px)`, top: resize === 'both' ? `calc(${pct(item.y + item.h)} - 7px)` : `calc(${pct(item.y)} - 7px)` }} />
      )}
    </>
  );
}
