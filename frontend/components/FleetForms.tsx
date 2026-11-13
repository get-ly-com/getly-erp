import { FormEvent, ReactNode, useState } from 'react';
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
  const [f, setF] = useState<Record<string, any>>(() => {
    const start: Record<string, any> = {};
    fields.forEach((x) => { start[x.key] = initial?.[x.key] ?? (x.type === 'checkbox' ? false : ''); });
    return start;
  });
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const result = await submit(f);
        toast.success(okText);
        onSaved(result);
      } catch (err: any) {
        toast.error('Could not save', { detail: err.message });
      }
    });
  };
  const set = (k: string, v: any) => setF((old) => ({ ...old, [k]: v }));
  const wide = fields.filter((x) => x.type === 'textarea');
  return (
    <Modal title={title} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        {intro}
        <div className="form-grid">
          {fields.filter((x) => x.type !== 'textarea').map((x) => x.type === 'checkbox' ? (
            <label key={x.key} style={{ flexDirection: 'row', alignItems: 'center', gap: 8 }}>
              <input type="checkbox" checked={!!f[x.key]} onChange={(e) => set(x.key, e.target.checked)} /> {x.label}
            </label>
          ) : x.type === 'select' ? (
            <label key={x.key}>{x.label}
              <select required={x.required} value={f[x.key]} onChange={(e) => set(x.key, e.target.value)}>
                {!x.required && <option value="">None</option>}
                {x.required && <option value="" disabled>Choose</option>}
                {(x.options || []).map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}
              </select>
            </label>
          ) : (
            <label key={x.key}>{x.label}
              <input type={x.type || 'text'} required={x.required} step={x.step || (x.type === 'number' ? 'any' : undefined)} min={x.type === 'number' ? 0 : undefined}
                value={f[x.key]} onChange={(e) => set(x.key, e.target.value)} />
              {x.hint && <span className="muted small">{x.hint}</span>}
            </label>
          ))}
        </div>
        {wide.map((x) => <label key={x.key}>{x.label}<textarea rows={2} value={f[x.key]} onChange={(e) => set(x.key, e.target.value)} /></label>)}
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

// Turn a datetime-local value into an ISO time the database can read with the viewer's time zone
export const isoLocal = (v: string) => (v ? new Date(v).toISOString() : '');

export const asText = (values: Record<string, any>) =>
  Object.fromEntries(Object.entries(values).map(([k, v]) => [k, typeof v === 'boolean' ? v : String(v ?? '')]));

export const call = (schema: string, fn: string, params: Record<string, unknown>) => rpc(schema, fn, params);

export function Tabs({ tabs, value, onChange }: { tabs: { key: string; label: string }[]; value: string; onChange: (k: string) => void }) {
  return (
    <div role="tablist" style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
      {tabs.map((t) => (
        <button key={t.key} role="tab" aria-selected={value === t.key} className={value === t.key ? 'primary small' : 'small'} onClick={() => onChange(t.key)}>{t.label}</button>
      ))}
    </div>
  );
}
