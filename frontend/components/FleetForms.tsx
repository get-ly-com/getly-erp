import { FormEvent, KeyboardEvent, ReactNode, useId, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export type Field = {
  key: string;
  label: string;
  type?: 'text' | 'number' | 'date' | 'datetime-local' | 'select' | 'checkbox' | 'textarea';
  options?: { value: string; label: string }[];
  required?: boolean;
  step?: string;
  hint?: string;
};

// One small form used by the fleet and aircraft pages: fields in, one database call out
export function QuickForm({ title, fields, initial, onClose, onSaved, submit, okText, intro }: {
  title: string;
  fields: Field[];
  initial?: Record<string, any>;
  onClose: () => void;
  onSaved: (result: any) => void;
  submit: (values: Record<string, any>) => Promise<any>;
  okText: string;
  intro?: ReactNode;
}) {
  const id = useId();
  const [f, setF] = useState<Record<string, any>>(() => {
    const start: Record<string, any> = {};
    fields.forEach((x) => { start[x.key] = initial?.[x.key] ?? (x.type === 'checkbox' ? false : ''); });
    return start;
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => {
    e.preventDefault();
    setError('');
    run(async () => {
      try {
        const result = await submit(f);
        toast.success(okText);
        onSaved(result);
      } catch (err: any) {
        // Shown in the form, next to the Save button, as well as in a toast
        setError(err.message);
        toast.error('Could not save', { detail: err.message });
      }
    });
  };
  const set = (k: string, v: any) => setF((old) => ({ ...old, [k]: v }));
  const wide = fields.filter((x) => x.type === 'textarea');
  const hintId = (k: string) => `${id}-${k}-hint`;
  return (
    <Modal title={title} onClose={onClose}>
      <form className="stack" onSubmit={save} aria-busy={busy}>
        {intro}
        <div className="form-grid">
          {fields.filter((x) => x.type !== 'textarea').map((x) => x.type === 'checkbox' ? (
            <label key={x.key} style={{ flexDirection: 'row', alignItems: 'center', gap: 8, minHeight: 44 }}>
              <input type="checkbox" checked={!!f[x.key]} onChange={(e) => set(x.key, e.target.checked)} /> {x.label}
            </label>
          ) : x.type === 'select' ? (
            <label key={x.key}>{x.label}{x.required && <span className="sr-only"> (required)</span>}
              <select required={x.required} value={f[x.key]} onChange={(e) => set(x.key, e.target.value)}>
                {!x.required && <option value="">None</option>}
                {x.required && <option value="" disabled>Choose</option>}
                {(x.options || []).map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}
              </select>
            </label>
          ) : (
            <label key={x.key}>{x.label}{x.required && <span className="sr-only"> (required)</span>}
              <input type={x.type || 'text'} required={x.required} step={x.step || (x.type === 'number' ? 'any' : undefined)} min={x.type === 'number' ? 0 : undefined}
                inputMode={x.type === 'number' ? 'decimal' : undefined}
                aria-describedby={x.hint ? hintId(x.key) : undefined}
                value={f[x.key]} onChange={(e) => set(x.key, e.target.value)} />
              {x.hint && <span id={hintId(x.key)} className="muted small">{x.hint}</span>}
            </label>
          ))}
        </div>
        {wide.map((x) => <label key={x.key}>{x.label}<textarea rows={2} value={f[x.key]} onChange={(e) => set(x.key, e.target.value)} /></label>)}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose} disabled={busy}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// Turn a datetime-local value into an ISO time the database can read with the viewer's time zone
export const isoLocal = (v: string) => (v ? new Date(v).toISOString() : '');

export const asText = (values: Record<string, any>) =>
  Object.fromEntries(Object.entries(values).map(([k, v]) => [k, typeof v === 'boolean' ? v : String(v ?? '')]));

export const call = (schema: string, fn: string, params: Record<string, unknown>) => rpc(schema, fn, params);

// Section tabs for the fleet, aircraft and car sales pages. Uses the app's own .tabs look (not primary buttons),
// so the page keeps one primary action. Arrow keys, Home and End move between tabs. An optional count shows
// how many rows each tab holds, and a flag marks a tab with something that needs attention.
export function Tabs({ tabs, value, onChange, label = 'Sections' }: {
  tabs: { key: string; label: string; count?: number; flag?: boolean }[];
  value: string;
  onChange: (k: string) => void;
  label?: string;
}) {
  const move = (event: KeyboardEvent<HTMLDivElement>) => {
    const at = Math.max(0, tabs.findIndex((t) => t.key === value));
    const next = event.key === 'ArrowRight' ? (at + 1) % tabs.length : event.key === 'ArrowLeft' ? (at - 1 + tabs.length) % tabs.length
      : event.key === 'Home' ? 0 : event.key === 'End' ? tabs.length - 1 : -1;
    if (next < 0) return;
    event.preventDefault();
    onChange(tabs[next].key);
    (event.currentTarget.querySelectorAll<HTMLButtonElement>('[role="tab"]')[next])?.focus();
  };
  return (
    <div className="tabs" role="tablist" aria-label={label} onKeyDown={move} style={{ flexWrap: 'wrap', maxWidth: '100%', marginBottom: 0 }}>
      {tabs.map((t) => (
        <button key={t.key} type="button" role="tab" aria-selected={value === t.key} tabIndex={value === t.key ? 0 : -1}
          className={value === t.key ? 'active' : ''} onClick={() => onChange(t.key)} style={{ minHeight: 44 }}>
          {t.label}
          {t.count != null && <span className="muted" style={{ fontVariantNumeric: 'tabular-nums' }}> ({t.count})</span>}
          {t.flag && <span aria-label=", needs attention" title="Needs attention" style={{ color: 'var(--danger)', fontWeight: 700 }}> !</span>}
        </button>
      ))}
    </div>
  );
}
