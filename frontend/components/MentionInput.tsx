import { ReactNode, useMemo, useRef, useState } from 'react';

type Person = { user_id: string; name: string };

// The word being typed after an "@" just before the cursor, or null
const activeWord = (text: string, caret: number) => {
  const found = /(^|\s)@([^\s@]{0,30})$/.exec(text.slice(0, caret));
  return found ? { start: caret - found[2].length - 1, query: found[2].toLowerCase() } : null;
};

// People whose "@Name" is still in the text; the server only alerts team members
export const mentionedIds = (text: string, people: Person[]) =>
  people.filter((p) => p.name && text.includes(`@${p.name}`)).map((p) => p.user_id).slice(0, 20);

// Comment text with @Name drawn as a highlight
export const withMentions = (text: string, people: Person[]): ReactNode[] => {
  const names = people.map((p) => p.name).filter(Boolean).sort((a, b) => b.length - a.length);
  if (!names.length || !text.includes('@')) return [text];
  const escaped = names.map((n) => n.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'));
  const parts = text.split(new RegExp(`(@(?:${escaped.join('|')}))`, 'g'));
  return parts.map((part, i) => (i % 2 === 1
    ? <span key={i} style={{ color: 'var(--accent)', fontWeight: 600 }}>{part}</span>
    : part));
};

// A text box that offers teammates while you type "@"
export default function MentionInput({ value, onChange, people, label, placeholder }: {
  value: string; onChange: (next: string) => void; people: Person[]; label: string; placeholder?: string;
}) {
  const input = useRef<HTMLInputElement>(null);
  const [caret, setCaret] = useState(0);
  const [pick, setPick] = useState(0);
  const word = activeWord(value, caret);
  const options = useMemo(() => (word
    ? people.filter((p) => p.name && p.name.toLowerCase().includes(word.query)).slice(0, 6)
    : []), [word?.query, word?.start, people]);

  const choose = (person: Person) => {
    if (!word) return;
    const next = `${value.slice(0, word.start)}@${person.name} ${value.slice(caret)}`;
    onChange(next);
    const spot = word.start + person.name.length + 2;
    setPick(0);
    requestAnimationFrame(() => { input.current?.focus(); input.current?.setSelectionRange(spot, spot); setCaret(spot); });
  };

  return (
    <div style={{ position: 'relative', flex: 1, minWidth: 0 }}>
      <input ref={input} aria-label={label} placeholder={placeholder} maxLength={5000} value={value}
        role="combobox" aria-expanded={options.length > 0} aria-autocomplete="list"
        style={{ width: '100%' }}
        onChange={(e) => { onChange(e.target.value); setCaret(e.target.selectionStart ?? e.target.value.length); setPick(0); }}
        onClick={(e) => setCaret(e.currentTarget.selectionStart ?? 0)}
        onKeyUp={(e) => { if (e.key.startsWith('Arrow') && !options.length) setCaret(e.currentTarget.selectionStart ?? 0); }}
        onKeyDown={(e) => {
          if (!options.length) return;
          if (e.key === 'ArrowDown') { e.preventDefault(); setPick((pick + 1) % options.length); }
          else if (e.key === 'ArrowUp') { e.preventDefault(); setPick((pick - 1 + options.length) % options.length); }
          else if (e.key === 'Enter' || e.key === 'Tab') { e.preventDefault(); choose(options[pick]); }
          else if (e.key === 'Escape') { e.preventDefault(); setCaret(0); }
        }} />
      {options.length > 0 && (
        <ul role="listbox" aria-label="People to mention"
          style={{ position: 'absolute', bottom: '100%', left: 0, margin: '0 0 4px', padding: 4, listStyle: 'none', minWidth: 200, maxWidth: '100%', background: 'var(--surface, #fff)', border: '1px solid var(--border)', borderRadius: 8, boxShadow: '0 6px 20px rgba(0,0,0,.12)', zIndex: 10 }}>
          {options.map((p, i) => (
            <li key={p.user_id} role="option" aria-selected={i === pick}>
              <button type="button" className="ghost always" onMouseDown={(e) => { e.preventDefault(); choose(p); }}
                style={{ width: '100%', textAlign: 'left', padding: '6px 8px', border: 0, background: i === pick ? 'var(--hover, rgba(0,0,0,.06))' : 'none' }}>
                {p.name}
              </button>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}
