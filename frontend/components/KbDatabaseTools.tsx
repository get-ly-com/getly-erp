// kb-database (8479): toolbar pieces for KbDatabase.tsx: filters, sorts, fields, field editor, CSV import
import type React from 'react';
import { useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import {
  COLORS, Choice, ERP_KINDS, ErpKind, FIELD_TYPES, Field, FieldType, Filter, OPS, Sort, ViewConfig,
  fromCsv, hasChoices, isAuto, opsFor, parseCsv
} from '@/components/KbDatabaseCells';

const popStyle: React.CSSProperties = {
  position: 'absolute', zIndex: 30, top: '100%', left: 0, marginTop: 4, minWidth: 320, padding: 12, display: 'grid', gap: 8,
  background: 'var(--surface, #fff)', border: '1px solid var(--border, #e5e7eb)', borderRadius: 8, boxShadow: '0 8px 24px rgba(0,0,0,.12)'
};

// A button that opens a small panel under it
export function Pop({ label, count, children }: { label: string; count?: number; children: (close: () => void) => React.ReactNode }) {
  const [open, setOpen] = useState(false);
  return (
    <div style={{ position: 'relative' }} onKeyDown={(e) => { if (e.key === 'Escape') setOpen(false); }}>
      <button type="button" className="small" aria-expanded={open} onClick={() => setOpen(!open)}>{label}{count ? ` (${count})` : ''}</button>
      {open && <div style={popStyle} role="dialog" aria-label={label}>{children(() => setOpen(false))}</div>}
    </div>
  );
}

export function FilterEditor({ config, fields, members, onChange }: {
  config: ViewConfig; fields: Field[]; members: { id: string; email: string }[]; onChange: (c: ViewConfig) => void;
}) {
  const filters = config.filters || [];
  const set = (next: Filter[]) => onChange({ ...config, filters: next });
  const byId = new Map(fields.map((f) => [f.id, f]));
  return (
    <>
      {filters.length > 1 && (
        <label style={{ display: 'flex', gap: 6, alignItems: 'center' }}>Show rows that match
          <select value={config.match || 'and'} onChange={(e) => onChange({ ...config, match: e.target.value as 'and' | 'or' })}>
            <option value="and">all of these</option><option value="or">any of these</option>
          </select>
        </label>
      )}
      {filters.length === 0 && <p className="muted" style={{ margin: 0 }}>No filters. Every row is shown.</p>}
      {filters.map((f, i) => {
        const field = byId.get(f.field);
        const ops = opsFor(field);
        const needs = OPS[f.op]?.needsValue;
        const update = (patch: Partial<Filter>) => set(filters.map((x, n) => (n === i ? { ...x, ...patch } : x)));
        return (
          <div key={i} style={{ display: 'flex', gap: 6, flexWrap: 'wrap', alignItems: 'center' }}>
            <select aria-label="Field" value={f.field} onChange={(e) => update({ field: e.target.value, op: opsFor(byId.get(e.target.value))[0], value: '' })}>
              {fields.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}
            </select>
            <select aria-label="Rule" value={f.op} onChange={(e) => update({ op: e.target.value })}>
              {ops.map((op) => <option key={op} value={op}>{OPS[op].label}</option>)}
            </select>
            {needs && field && (hasChoices(field) ? (
              <select aria-label="Value" value={f.value || ''} onChange={(e) => update({ value: e.target.value })}>
                <option value="">Choose</option>
                {(field.options.choices || []).map((c) => <option key={c.id} value={c.id}>{c.label}</option>)}
              </select>
            ) : field.type === 'person' || field.type === 'created_by' || field.type === 'edited_by' ? (
              <select aria-label="Value" value={f.value || ''} onChange={(e) => update({ value: e.target.value })}>
                <option value="">Choose</option>
                {members.map((m) => <option key={m.id} value={m.id}>{m.email}</option>)}
              </select>
            ) : (
              <input aria-label="Value" style={{ width: 130 }} type={field.type === 'number' ? 'number' : ['date', 'created_at', 'edited_at'].includes(field.type) ? 'date' : 'text'}
                value={f.value || ''} onChange={(e) => update({ value: e.target.value })} />
            ))}
            <button type="button" className="small" aria-label="Remove filter" onClick={() => set(filters.filter((_, n) => n !== i))}>✕</button>
          </div>
        );
      })}
      <div><button type="button" className="small" disabled={!fields.length}
        onClick={() => set([...filters, { field: fields[0].id, op: opsFor(fields[0])[0], value: '' }])}>Add a filter</button></div>
    </>
  );
}

export function SortEditor({ config, fields, onChange }: { config: ViewConfig; fields: Field[]; onChange: (c: ViewConfig) => void }) {
  const sorts = config.sorts || [];
  const set = (next: Sort[]) => onChange({ ...config, sorts: next });
  return (
    <>
      {sorts.length === 0 && <p className="muted" style={{ margin: 0 }}>No sorting. Rows keep the order they were added.</p>}
      {sorts.map((s, i) => (
        <div key={i} style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
          <select aria-label="Sort by" value={s.field} onChange={(e) => set(sorts.map((x, n) => (n === i ? { ...x, field: e.target.value } : x)))}>
            {fields.map((f) => <option key={f.id} value={f.id}>{f.name}</option>)}
          </select>
          <select aria-label="Direction" value={s.dir} onChange={(e) => set(sorts.map((x, n) => (n === i ? { ...x, dir: e.target.value as Sort['dir'] } : x)))}>
            <option value="asc">A to Z, low to high, oldest first</option><option value="desc">Z to A, high to low, newest first</option>
          </select>
          <button type="button" className="small" aria-label="Remove sort" onClick={() => set(sorts.filter((_, n) => n !== i))}>✕</button>
        </div>
      ))}
      {sorts.length < 3 && <div><button type="button" className="small" disabled={!fields.length} onClick={() => set([...sorts, { field: fields[0].id, dir: 'asc' }])}>Add a sort</button></div>}
    </>
  );
}

// Show / hide fields in this view, change their order (editors), edit or add fields
export function FieldsPanel({ config, fields, canEdit, onChange, onEdit, onAdd, onMove }: {
  config: ViewConfig; fields: Field[]; canEdit: boolean; onChange: (c: ViewConfig) => void;
  onEdit: (f: Field) => void; onAdd: () => void; onMove: (id: string, by: -1 | 1) => void;
}) {
  const hidden = new Set(config.hidden || []);
  return (
    <>
      <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 4, maxHeight: 320, overflow: 'auto' }}>
        {fields.map((f, i) => (
          <li key={f.id} style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
            <label style={{ flex: 1, display: 'flex', gap: 6, alignItems: 'center', fontWeight: 400 }}>
              <input type="checkbox" checked={!hidden.has(f.id)} onChange={(e) => {
                const next = new Set(hidden); if (e.target.checked) next.delete(f.id); else next.add(f.id);
                onChange({ ...config, hidden: Array.from(next) });
              }} />
              {f.name} <span className="muted" style={{ fontSize: 12 }}>{FIELD_TYPES.find((t) => t.value === f.type)?.label}</span>
            </label>
            {canEdit && <>
              <button type="button" className="small" aria-label={`Move ${f.name} up`} disabled={i === 0} onClick={() => onMove(f.id, -1)}>↑</button>
              <button type="button" className="small" aria-label={`Move ${f.name} down`} disabled={i === fields.length - 1} onClick={() => onMove(f.id, 1)}>↓</button>
              <button type="button" className="small" onClick={() => onEdit(f)}>Edit</button>
            </>}
          </li>
        ))}
      </ul>
      {canEdit && <div><button type="button" className="small primary" onClick={onAdd}>Add a field</button></div>}
    </>
  );
}

const newChoiceId = () => Math.random().toString(36).slice(2, 10);
const COLOR_NAMES = Object.keys(COLORS);

// Add or change one field
export function FieldEditor({ pageId, field, onClose, onSaved, onDeleted }: {
  pageId: string; field: Field | null; onClose: () => void; onSaved: (f: Field) => void; onDeleted: (id: string) => void;
}) {
  const [name, setName] = useState(field?.name || '');
  const [type, setType] = useState<FieldType>(field?.type || 'text');
  const [choices, setChoices] = useState<Choice[]>(field?.options.choices || []);
  const [format, setFormat] = useState(field?.options.format || 'plain');
  const [currency, setCurrency] = useState(field?.options.currency || '');
  const [record, setRecord] = useState<ErpKind>(field?.options.record || 'customer');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const choicey = type === 'select' || type === 'multi_select' || type === 'status';

  const save = async () => {
    setBusy(true); setError('');
    try {
      const options: any = {};
      if (choicey) options.choices = choices.filter((c) => c.label.trim()).map((c) => ({ ...c, label: c.label.trim().slice(0, 60) }));
      if (type === 'number') { options.format = format; if (currency.trim()) options.currency = currency.trim().toUpperCase().slice(0, 3); }
      if (type === 'erp') options.record = record;
      const saved = await rpc<Field>('docs', 'kb_db_field_save', { p_page: pageId, p_field: field?.id || null, p_name: name, p_type: type, p_options: options });
      onSaved(saved);
    } catch (err: any) {
      setError(err.message);
    } finally { setBusy(false); }
  };
  const remove = async () => {
    if (!field || !window.confirm(`Delete the field “${field.name}” and its values in every row?`)) return;
    try { await rpc('docs', 'kb_db_field_delete', { p_page: pageId, p_field: field.id }); onDeleted(field.id); } catch (err: any) { setError(err.message); }
  };

  return (
    <Modal title={field ? `Edit field: ${field.name}` : 'Add a field'} onClose={onClose}>
      <div className="stack">
        <label>Name<input autoFocus maxLength={80} value={name} onChange={(e) => setName(e.target.value)} /></label>
        <label>Type
          <select value={type} onChange={(e) => setType(e.target.value as FieldType)}>
            {FIELD_TYPES.map((t) => <option key={t.value} value={t.value}>{t.label}</option>)}
          </select>
        </label>
        {field && field.type !== type && !isAuto(field) && <p className="muted" role="note">Changing the type clears this field in every row.</p>}
        {type === 'number' && (
          <div style={{ display: 'flex', gap: 8 }}>
            <label>Show as
              <select value={format} onChange={(e) => setFormat(e.target.value as any)}>
                <option value="plain">Number</option><option value="money">Money</option><option value="percent">Percent</option>
              </select>
            </label>
            {format === 'money' && <label>Currency<input maxLength={3} placeholder="Company currency" value={currency} onChange={(e) => setCurrency(e.target.value)} /></label>}
          </div>
        )}
        {type === 'erp' && (
          <label>Links to
            <select value={record} onChange={(e) => setRecord(e.target.value as ErpKind)}>
              {ERP_KINDS.map((k) => <option key={k.value} value={k.value}>{k.label}</option>)}
            </select>
            <span className="muted" style={{ fontWeight: 400 }}>People who can’t see that part of the ERP see “You don’t have access to this”.</span>
          </label>
        )}
        {choicey && (
          <fieldset style={{ display: 'grid', gap: 6 }}>
            <legend>Choices</legend>
            {choices.map((c, i) => (
              <div key={c.id} style={{ display: 'flex', gap: 6 }}>
                <input aria-label="Choice name" maxLength={60} value={c.label} onChange={(e) => setChoices(choices.map((x, n) => (n === i ? { ...x, label: e.target.value } : x)))} />
                <select aria-label="Colour" value={c.color} onChange={(e) => setChoices(choices.map((x, n) => (n === i ? { ...x, color: e.target.value } : x)))}>
                  {COLOR_NAMES.map((col) => <option key={col} value={col}>{col}</option>)}
                </select>
                <button type="button" className="small" aria-label="Remove choice" onClick={() => setChoices(choices.filter((_, n) => n !== i))}>✕</button>
              </div>
            ))}
            {choices.length < 50 && <div><button type="button" className="small"
              onClick={() => setChoices([...choices, { id: newChoiceId(), label: '', color: COLOR_NAMES[choices.length % COLOR_NAMES.length] }])}>Add a choice</button></div>}
          </fieldset>
        )}
        {error && <p role="alert" className="muted" style={{ color: 'var(--danger, #b91c1c)' }}>{error}</p>}
        <div className="form-actions">
          <button type="button" className="primary" disabled={busy || !name.trim()} onClick={save}>{busy ? 'Saving…' : 'Save field'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
          {field && <button type="button" className="danger" onClick={remove}>Delete field</button>}
        </div>
      </div>
    </Modal>
  );
}

// Import a CSV: the first line names the columns; columns are matched to fields by name, others are skipped
export function CsvImport({ pageId, fields, members, room, onClose, onDone }: {
  pageId: string; fields: Field[]; members: { id: string; email: string }[]; room: number; onClose: () => void; onDone: () => void;
}) {
  const [table, setTable] = useState<string[][] | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const head = table?.[0] || [];
  const match = head.map((h) => fields.find((f) => !isAuto(f) && f.name.trim().toLowerCase() === h.trim().toLowerCase()) || null);
  const body = (table || []).slice(1);

  const read = async (file?: File) => {
    setError('');
    if (!file) return;
    if (file.size > 5 * 1024 * 1024) { setError('Choose a file under 5 MB.'); return; }
    setTable(parseCsv(await file.text()));
  };
  const run = async () => {
    if (!body.length) return;
    if (body.length > room) { setError(`There is room for ${room} more rows in this database.`); return; }
    setBusy(true);
    try {
      const emails = new Map(members.map((m) => [m.email.toLowerCase(), m.id]));
      const rows = body.map((cells) => {
        const values: Record<string, any> = {};
        match.forEach((f, i) => { if (f) { const v = fromCsv(f, cells[i] || '', emails); if (v !== undefined) values[f.id] = v; } });
        return values;
      });
      let done = 0;
      for (let i = 0; i < rows.length; i += 2000) done += await rpc<number>('docs', 'kb_db_rows_import', { p_page: pageId, p_rows: rows.slice(i, i + 2000) });
      toast.success(`${done} rows imported`);
      onDone();
    } catch (err: any) {
      setError(err.message);
    } finally { setBusy(false); }
  };

  return (
    <Modal title="Import a CSV file" onClose={onClose}>
      <div className="stack">
        <p className="muted" style={{ margin: 0 }}>The first line must hold the column names. Columns whose name matches a field are imported; the rest are skipped. Choices are matched by name and people by email.</p>
        <input type="file" accept=".csv,text/csv" aria-label="CSV file" onChange={(e) => read(e.target.files?.[0])} />
        {table && (
          <ul style={{ margin: 0 }}>
            {head.map((h, i) => <li key={i}>{h || '(no name)'} → {match[i] ? <strong>{match[i]!.name}</strong> : <span className="muted">skipped</span>}</li>)}
          </ul>
        )}
        {table && <p style={{ margin: 0 }}>{body.length} rows to import.</p>}
        {error && <p role="alert" style={{ color: 'var(--danger, #b91c1c)', margin: 0 }}>{error}</p>}
        <div className="form-actions">
          <button type="button" className="primary" disabled={busy || !body.length || !match.some(Boolean)} onClick={run}>{busy ? 'Importing…' : 'Import rows'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </div>
    </Modal>
  );
}
