import { useEffect, useRef, useState } from 'react';
import { Glyph } from '@/components/DiscussParts';
import s from '@/styles/discuss.module.css';

// Reminder choices, shared by the chat and the Saved page. Times are the viewer's local time.
const inMinutes = (n: number) => new Date(Date.now() + n * 60_000).toISOString();
const atNine = (addDays: (d: Date) => void) => () => {
  const d = new Date();
  addDays(d);
  d.setHours(9, 0, 0, 0);
  return d.toISOString();
};

export const REMIND = [
  { value: '20m', label: 'In 20 minutes', at: () => inMinutes(20) },
  { value: '1h', label: 'In 1 hour', at: () => inMinutes(60) },
  { value: '3h', label: 'In 3 hours', at: () => inMinutes(180) },
  { value: 'tomorrow', label: 'Tomorrow at 9:00', at: atNine((d) => d.setDate(d.getDate() + 1)) },
  { value: 'week', label: 'Next Monday at 9:00', at: atNine((d) => d.setDate(d.getDate() + (((8 - d.getDay()) % 7) || 7))) }
];

export const reminderTime = (iso: string) =>
  new Date(iso).toLocaleString(undefined, { weekday: 'short', day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit' });

// "Remind me" button on a message: picks a time, and the bell alerts when it comes due
export function RemindButton({ onPick }: { onPick: (at: string) => void }) {
  const [open, setOpen] = useState(false);
  const box = useRef<HTMLSpanElement>(null);

  useEffect(() => {
    if (!open) return;
    const close = (e: MouseEvent) => { if (!box.current?.contains(e.target as Node)) setOpen(false); };
    const esc = (e: KeyboardEvent) => { if (e.key === 'Escape') setOpen(false); };
    document.addEventListener('click', close);
    document.addEventListener('keydown', esc);
    return () => { document.removeEventListener('click', close); document.removeEventListener('keydown', esc); };
  }, [open]);

  return (
    <span className={s.remindBox} ref={box}>
      <button type="button" className={s.tool} aria-label="Remind me about this" title="Remind me" aria-expanded={open} onClick={() => setOpen(!open)}>
        <Glyph name="clock" size={16} />
      </button>
      {open && (
        <span className={s.remindMenu} role="menu">
          <strong>Remind me</strong>
          {REMIND.map((o) => (
            <button key={o.value} type="button" role="menuitem" onClick={() => { setOpen(false); onPick(o.at()); }}>{o.label}</button>
          ))}
        </span>
      )}
    </span>
  );
}
