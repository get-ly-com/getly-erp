import { KeyboardEvent, useRef } from 'react';
import s from '@/styles/ui.module.css';

// A small set of mutually exclusive choices (2 to 5): a view switch, a date range, a filter.
// Behaves as a radio group: Tab lands on the chosen option; arrow keys, Home and End move and choose.
// For switching whole panels of content, use the global .tabs class instead.
export type SegmentedOption<T extends string> = { value: T; label: string; disabled?: boolean };

export default function Segmented<T extends string>({ options, value, onChange, label, size }: {
  options: SegmentedOption<NoInfer<T>>[];
  value: T;
  onChange: (value: NoInfer<T>) => void;
  label: string;
  size?: 'sm' | 'md';
}) {
  const box = useRef<HTMLDivElement>(null);
  const enabled = options.filter((o) => !o.disabled);
  const anyChosen = options.some((o) => o.value === value && !o.disabled);

  const move = (event: KeyboardEvent<HTMLDivElement>) => {
    if (!enabled.length) return;
    const at = Math.max(0, enabled.findIndex((o) => o.value === value));
    let next = -1;
    if (event.key === 'ArrowRight' || event.key === 'ArrowDown') next = (at + 1) % enabled.length;
    else if (event.key === 'ArrowLeft' || event.key === 'ArrowUp') next = (at - 1 + enabled.length) % enabled.length;
    else if (event.key === 'Home') next = 0;
    else if (event.key === 'End') next = enabled.length - 1;
    if (next < 0) return;
    event.preventDefault();
    const choice = enabled[next];
    onChange(choice.value);
    const buttons = box.current?.querySelectorAll<HTMLButtonElement>('button[role="radio"]');
    buttons?.[options.indexOf(choice)]?.focus();
  };

  return (
    <div ref={box} role="radiogroup" aria-label={label} className={`${s.seg} ${size === 'sm' ? s.sm : ''}`} onKeyDown={move}>
      {options.map((o, i) => {
        const on = o.value === value;
        const focusable = on || (!anyChosen && o === enabled[0]);
        return (
          <button key={o.value} type="button" role="radio" aria-checked={on}
            tabIndex={focusable ? 0 : -1} disabled={o.disabled} onClick={() => onChange(o.value)} data-index={i}>
            {o.label}
          </button>
        );
      })}
    </div>
  );
}
