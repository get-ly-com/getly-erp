import { ReactNode } from 'react';

// Form fields for the platform admin pages, matching PlatformAskModal: visible label, problem shown next to the
// field and read out by screen readers.
type Base = { id: string; label: string; error?: string; help?: string; optional?: boolean };

function Wrap({ id, label, error, help, optional, children }: Base & { children: ReactNode }) {
  return (
    <label htmlFor={id}>{label}{optional && <span className="muted small"> (optional)</span>}
      {children}
      {(error || help) && (
        <span id={`${id}-note`} className={error ? 'small' : 'muted small'} style={error ? { color: 'var(--danger)' } : undefined}>{error || help}</span>
      )}
    </label>
  );
}

const described = (b: Base) => ({ 'aria-invalid': b.error ? true : undefined, 'aria-describedby': b.error || b.help ? `${b.id}-note` : undefined });

export function TextField(p: Base & { value: string; onChange: (v: string) => void; type?: string; placeholder?: string; autoFocus?: boolean }) {
  return (
    <Wrap {...p}>
      <input id={p.id} type={p.type || 'text'} value={p.value} placeholder={p.placeholder} autoFocus={p.autoFocus} {...described(p)}
        onChange={(e) => p.onChange(e.target.value)} />
    </Wrap>
  );
}

export function AreaField(p: Base & { value: string; onChange: (v: string) => void; rows?: number; placeholder?: string }) {
  return (
    <Wrap {...p}>
      <textarea id={p.id} rows={p.rows || 4} value={p.value} placeholder={p.placeholder} {...described(p)} onChange={(e) => p.onChange(e.target.value)} />
    </Wrap>
  );
}

export function SelectField(p: Base & { value: string; onChange: (v: string) => void; options: { value: string; label: string }[] }) {
  return (
    <Wrap {...p}>
      <select id={p.id} value={p.value} {...described(p)} onChange={(e) => p.onChange(e.target.value)}>
        {p.options.map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}
      </select>
    </Wrap>
  );
}

// Focus the first field with a problem after a refused submit
export const focusFirst = (prefix: string, errors: Record<string, string> | null) => {
  const first = errors && Object.keys(errors)[0];
  if (first) document.getElementById(`${prefix}-${first}`)?.focus();
};
