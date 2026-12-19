import { FormEvent, useState } from 'react';
import Drawer from '@/components/Drawer';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { api, formatDate } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/projects.module.css';

export type Field = {
  id: string; name: string; kind: 'text' | 'number' | 'date' | 'dropdown' | 'checkbox' | 'person';
  options: { id: string; label: string }[]; show_on_card: boolean;
};
type Person = { user_id: string; name: string };

export const KIND_LABELS: Record<Field['kind'], string> = {
  text: 'Text', number: 'Number', date: 'Date', dropdown: 'Dropdown', checkbox: 'Tick box', person: 'Person'
};

// What a stored value looks like to a person, or '' when the task has none
export const showValue = (field: Field, value: any, people: Person[]) => {
  if (value === undefined || value === null || value === '') return '';
  if (field.kind === 'checkbox') return value ? 'Yes' : '';
  if (field.kind === 'dropdown') return field.options.find((o) => o.id === value)?.label || '';
  if (field.kind === 'person') return people.find((p) => p.user_id === value)?.name || 'Former member';
  if (field.kind === 'date') return formatDate(value);
  return String(value);
};

// The "Risk: High" style choices for filtering a project's tasks
export const fieldFilterChoices = (fields: Field[]) => fields.flatMap((f) => {
  if (f.kind === 'dropdown') return f.options.map((o) => ({ key: `${f.id}|${o.id}`, label: `${f.name}: ${o.label}` }));
  if (f.kind === 'checkbox') return [{ key: `${f.id}|true`, label: `${f.name}: yes` }];
  return [];
});
export const matchesFieldFilter = (task: any, key: string) => {
  const [fieldId, value] = key.split('|');
  const stored = task.custom?.[fieldId];
  return value === 'true' ? stored === true : stored === value;
};

// Small tags on a board card for the fields marked "show on cards"
export function FieldChips({ fields, task, people }: { fields: Field[]; task: any; people: Person[] }) {
  const shown = fields.filter((f) => f.show_on_card)
    .map((f) => ({ f, text: showValue(f, task.custom?.[f.id], people) })).filter((x) => x.text);
  if (shown.length === 0) return null;
  return <>{shown.map(({ f, text }) => <span key={f.id} title={f.name}>{f.kind === 'checkbox' ? f.name : `${f.name}: ${text}`}</span>)}</>;
}

// The fields on one task, saved as each one changes
export function TaskFields({ fields, task, people, editable, onSaved }: {
  fields: Field[]; task: any; people: Person[]; editable: boolean; onSaved: () => Promise<void>;
}) {
  const [error, setError] = useState('');
  const [draft, setDraft] = useState<Record<string, string>>({});
  if (fields.length === 0) return null;
  const save = async (field: Field, value: any) => {
    try {
      setError('');
      await api.put(`/api/projects/tasks/${task.id}`, { custom: { [field.id]: value } });
      setDraft((d) => { const { [field.id]: _gone, ...rest } = d; return rest; });
      await onSaved();
    } catch (err: any) {
      setError(err.message);
    }
  };
  const stored = (f: Field) => task.custom?.[f.id];
  const typed = (f: Field) => (f.id in draft ? draft[f.id] : stored(f) ?? '');
  const field = (f: Field) => {
    if (!editable) return <span>{showValue(f, stored(f), people) || <span className="muted">Not set</span>}</span>;
    if (f.kind === 'checkbox') {
      return <input type="checkbox" checked={stored(f) === true} onChange={(e) => save(f, e.target.checked)} aria-label={f.name} />;
    }
    if (f.kind === 'dropdown' || f.kind === 'person') {
      const choices = f.kind === 'dropdown' ? f.options.map((o) => ({ id: o.id, label: o.label })) : people.map((p) => ({ id: p.user_id, label: p.name }));
      return (
        <select aria-label={f.name} value={stored(f) || ''} onChange={(e) => save(f, e.target.value || null)}>
          <option value="">Not set</option>
          {choices.map((c) => <option key={c.id} value={c.id}>{c.label}</option>)}
        </select>
      );
    }
    const type = f.kind === 'text' ? 'text' : f.kind;
    return (
      <input aria-label={f.name} type={type} maxLength={f.kind === 'text' ? 500 : undefined} value={typed(f)}
        onChange={(e) => setDraft({ ...draft, [f.id]: e.target.value })}
        onBlur={() => { if (f.id in draft && String(draft[f.id]) !== String(stored(f) ?? '')) save(f, draft[f.id] === '' ? null : draft[f.id]); }} />
    );
  };
  return (
    <section className={s.section}>
      <h3>Custom fields</h3>
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))', gap: 10 }}>
        {fields.map((f) => <label key={f.id} style={{ display: 'grid', gap: 4 }}><span className="muted">{f.name}</span>{field(f)}</label>)}
      </div>
      <ErrorNotice message={error} />
    </section>
  );
}

// Add, rename and remove a project's fields (project lead only)
export function FieldManager({ open, projectId, fields, onClose, onChanged }: {
  open: boolean; projectId: string; fields: Field[]; onClose: () => void; onChanged: () => Promise<void>;
}) {
  const { busy, run } = useSubmit();
  const [error, setError] = useState('');
  const [name, setName] = useState('');
  const [kind, setKind] = useState<Field['kind']>('text');
  const [options, setOptions] = useState('');
  const [onCard, setOnCard] = useState(false);
  const [confirm, setConfirm] = useState<string | null>(null);

  const add = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        setError('');
        const list = options.split('\n').map((line) => line.trim()).filter(Boolean);
        await api.post(`/api/projects/${projectId}/fields`, { name, kind, show_on_card: onCard, ...(kind === 'dropdown' ? { options: list } : {}) });
        toast.success('Field added', { detail: name });
        setName(''); setOptions(''); setOnCard(false); setKind('text');
        await onChanged();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const toggleCard = (f: Field) => run(async () => {
    try { setError(''); await api.put(`/api/projects/${projectId}/fields/${f.id}`, { show_on_card: !f.show_on_card }); await onChanged(); }
    catch (err: any) { setError(err.message); }
  });
  const remove = (f: Field) => run(async () => {
    try {
      setError('');
      await api.delete(`/api/projects/fields/${f.id}`);
      toast.success('Field removed', { detail: f.name });
      setConfirm(null);
      await onChanged();
    } catch (err: any) { setError(err.message); }
  });

  return (
    <Drawer open={open} title="Custom fields" subtitle="Extra details you track on every task of this project" onClose={onClose}>
      <div className="stack">
        <ErrorNotice message={error} />
        {fields.length === 0 && <p className="muted" style={{ margin: 0 }}>No fields yet. Add one below, like a budget code, a risk level or a reviewer.</p>}
        <ul style={{ listStyle: 'none', padding: 0, margin: 0, display: 'grid', gap: 8 }}>
          {fields.map((f) => (
            <li key={f.id} className="card" style={{ padding: 10, display: 'grid', gap: 6 }}>
              <div style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
                <strong style={{ flex: 1 }}>{f.name}</strong>
                <span className="muted">{KIND_LABELS[f.kind]}</span>
                <label style={{ display: 'flex', gap: 4, alignItems: 'center' }}>
                  <input type="checkbox" checked={f.show_on_card} disabled={busy} onChange={() => toggleCard(f)} /> On cards
                </label>
                {confirm === f.id
                  ? <><button type="button" className="small danger always" disabled={busy} onClick={() => remove(f)}>Remove it and its values</button>
                    <button type="button" className="small ghost always" onClick={() => setConfirm(null)}>Keep</button></>
                  : <button type="button" className="small ghost always" onClick={() => setConfirm(f.id)}>Remove</button>}
              </div>
              {f.kind === 'dropdown' && <span className="muted">{f.options.map((o) => o.label).join(' · ')}</span>}
            </li>
          ))}
        </ul>
        {fields.length < 20 && (
          <form onSubmit={add} className={s.section}>
            <h3>Add a field</h3>
            <label>Name<input required maxLength={60} value={name} onChange={(e) => setName(e.target.value)} placeholder="Budget code" /></label>
            <label>Type
              <select value={kind} onChange={(e) => setKind(e.target.value as Field['kind'])}>
                {Object.entries(KIND_LABELS).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
              </select>
            </label>
            {kind === 'dropdown' && (
              <label>Options, one per line
                <textarea required rows={4} value={options} onChange={(e) => setOptions(e.target.value)} placeholder={'Low\nMedium\nHigh'} />
              </label>
            )}
            <label style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
              <input type="checkbox" checked={onCard} onChange={(e) => setOnCard(e.target.checked)} /> Show on board cards
            </label>
            <button disabled={busy || !name.trim()} aria-busy={busy || undefined}>{busy ? 'Adding…' : 'Add field'}</button>
          </form>
        )}
      </div>
    </Drawer>
  );
}
