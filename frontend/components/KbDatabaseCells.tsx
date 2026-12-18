// kb-database (8479): field types, value display and editing, filters, sorts and CSV for KbDatabase.tsx
import { KeyboardEvent, useEffect, useState } from 'react';
import { select } from '@/components/DocsUi';
import { formatDate, isUuid, money } from '@/lib/api';
import { rpc } from '@/lib/db';

export type FieldType = 'text' | 'number' | 'date' | 'select' | 'multi_select' | 'person' | 'checkbox' | 'url' | 'email' | 'status'
  | 'page' | 'erp' | 'created_by' | 'created_at' | 'edited_by' | 'edited_at';
export type Choice = { id: string; label: string; color: string };
export type FieldOptions = { choices?: Choice[]; format?: 'plain' | 'money' | 'percent'; currency?: string; record?: ErpKind };
export type Field = { id: string; name: string; type: FieldType; options: FieldOptions; position: number };
export type Row = {
  id: string; values: Record<string, any>; position: number; row_page_id: string | null;
  created_by: string | null; created_at: string; updated_by: string | null; updated_at: string;
};
export type Filter = { field: string; op: string; value?: string };
export type Sort = { field: string; dir: 'asc' | 'desc' };
export type ViewType = 'table' | 'board' | 'calendar' | 'list' | 'gallery';
export type ViewConfig = { filters?: Filter[]; match?: 'and' | 'or'; sorts?: Sort[]; group_by?: string; date_field?: string; hidden?: string[] };
export type View = { id: string; name: string; type: ViewType; config: ViewConfig };
export type ErpKind = 'customer' | 'supplier' | 'item' | 'project';
export type Ctx = {
  members: Map<string, string>;
  pages: Record<string, { title: string; icon: string }>;
  erp: Record<string, string | null>;
};

export const FIELD_TYPES: { value: FieldType; label: string }[] = [
  { value: 'text', label: 'Text' }, { value: 'number', label: 'Number' }, { value: 'date', label: 'Date' },
  { value: 'select', label: 'Select' }, { value: 'multi_select', label: 'Multi-select' }, { value: 'status', label: 'Status' },
  { value: 'person', label: 'Person' }, { value: 'checkbox', label: 'Checkbox' }, { value: 'url', label: 'Web link' },
  { value: 'email', label: 'Email' }, { value: 'page', label: 'Page link' }, { value: 'erp', label: 'ERP record' },
  { value: 'created_by', label: 'Created by' }, { value: 'created_at', label: 'Created on' },
  { value: 'edited_by', label: 'Last edited by' }, { value: 'edited_at', label: 'Last edited on' }
];
export const ERP_KINDS: { value: ErpKind; label: string }[] = [
  { value: 'customer', label: 'Customer' }, { value: 'supplier', label: 'Supplier' }, { value: 'item', label: 'Item' }, { value: 'project', label: 'Project' }
];
export const COLORS: Record<string, string> = {
  grey: '#e5e7eb', blue: '#dbeafe', green: '#dcfce7', yellow: '#fef9c3', red: '#fee2e2', purple: '#ede9fe', orange: '#ffedd5'
};
export const AUTO_TYPES: FieldType[] = ['created_by', 'created_at', 'edited_by', 'edited_at'];
export const isAuto = (f: Field) => AUTO_TYPES.includes(f.type);
export const hasChoices = (f?: Field) => !!f && (f.type === 'select' || f.type === 'multi_select' || f.type === 'status');

// The raw value of a field on a row (auto fields read the row's own columns)
export function cellValue(row: Row, field: Field): any {
  switch (field.type) {
    case 'created_by': return row.created_by;
    case 'created_at': return row.created_at;
    case 'edited_by': return row.updated_by;
    case 'edited_at': return row.updated_at;
    default: return row.values[field.id];
  }
}

const choiceLabel = (f: Field, id: string) => f.options.choices?.find((c) => c.id === id)?.label || '';

// Plain text for a value: used for search, CSV and sorting
export function textOf(field: Field, value: any, ctx: Ctx): string {
  if (value === undefined || value === null || value === '') return '';
  switch (field.type) {
    case 'number': return formatNumber(field, value);
    case 'date': return formatDate(String(value));
    case 'created_at': case 'edited_at': return formatDate(String(value));
    case 'select': case 'status': return choiceLabel(field, String(value));
    case 'multi_select': return (Array.isArray(value) ? value : []).map((id) => choiceLabel(field, id)).filter(Boolean).join(', ');
    case 'person': case 'created_by': case 'edited_by': return ctx.members.get(String(value)) || '';
    case 'checkbox': return value ? 'Yes' : 'No';
    case 'page': return ctx.pages[String(value)]?.title || '';
    case 'erp': { const name = ctx.erp[String(value)]; return name && name !== 'denied' ? name : ''; }
    default: return String(value);
  }
}

export function formatNumber(field: Field, value: any): string {
  const n = Number(value);
  if (!Number.isFinite(n)) return '';
  if (field.options.format === 'money') return money(n, field.options.currency || undefined);
  if (field.options.format === 'percent') return `${n.toLocaleString(undefined, { maximumFractionDigits: 2 })}%`;
  return n.toLocaleString(undefined, { maximumFractionDigits: 6 });
}

// ---------- filters and sorts ----------

export const OPS: Record<string, { label: string; needsValue: boolean }> = {
  contains: { label: 'contains', needsValue: true },
  not_contains: { label: 'does not contain', needsValue: true },
  is: { label: 'is', needsValue: true },
  is_not: { label: 'is not', needsValue: true },
  gt: { label: 'more than / after', needsValue: true },
  lt: { label: 'less than / before', needsValue: true },
  empty: { label: 'is empty', needsValue: false },
  not_empty: { label: 'is not empty', needsValue: false },
  checked: { label: 'is ticked', needsValue: false },
  unchecked: { label: 'is not ticked', needsValue: false }
};

export function opsFor(field?: Field): string[] {
  if (!field) return [];
  if (field.type === 'checkbox') return ['checked', 'unchecked'];
  if (field.type === 'number' || field.type === 'date' || field.type === 'created_at' || field.type === 'edited_at') return ['is', 'gt', 'lt', 'empty', 'not_empty'];
  if (hasChoices(field) || field.type === 'person' || field.type === 'created_by' || field.type === 'edited_by') return ['is', 'is_not', 'empty', 'not_empty'];
  return ['contains', 'not_contains', 'is', 'is_not', 'empty', 'not_empty'];
}

const isEmpty = (v: any) => v === undefined || v === null || v === '' || (Array.isArray(v) && v.length === 0);
const cmpValue = (field: Field, v: any) => {
  if (field.type === 'number') return Number(v);
  if (field.type === 'date' || field.type === 'created_at' || field.type === 'edited_at') return String(v || '').slice(0, 10);
  return String(v ?? '');
};

function passes(row: Row, filter: Filter, fields: Map<string, Field>, ctx: Ctx): boolean {
  const field = fields.get(filter.field);
  if (!field) return true;
  const raw = cellValue(row, field);
  const want = filter.value ?? '';
  switch (filter.op) {
    case 'empty': return isEmpty(raw);
    case 'not_empty': return !isEmpty(raw);
    case 'checked': return raw === true;
    case 'unchecked': return raw !== true;
    case 'contains': return textOf(field, raw, ctx).toLowerCase().includes(want.toLowerCase());
    case 'not_contains': return !textOf(field, raw, ctx).toLowerCase().includes(want.toLowerCase());
    case 'is': case 'is_not': {
      let hit: boolean;
      if (field.type === 'multi_select') hit = Array.isArray(raw) && raw.includes(want);
      else if (hasChoices(field) || field.type === 'person' || field.type === 'created_by' || field.type === 'edited_by') hit = String(raw ?? '') === want;
      else if (field.type === 'number') hit = !isEmpty(raw) && Number(raw) === Number(want);
      else if (field.type === 'date' || field.type === 'created_at' || field.type === 'edited_at') hit = String(raw || '').slice(0, 10) === want;
      else hit = textOf(field, raw, ctx).toLowerCase() === want.toLowerCase();
      return filter.op === 'is' ? hit : !hit;
    }
    case 'gt': case 'lt': {
      if (isEmpty(raw) || want === '') return false;
      const a = cmpValue(field, raw);
      const b = field.type === 'number' ? Number(want) : want;
      return filter.op === 'gt' ? a > b : a < b;
    }
    default: return true;
  }
}

// Rows a view shows, in order
export function applyView(rows: Row[], config: ViewConfig, fieldList: Field[], ctx: Ctx, search: string): Row[] {
  const fields = new Map(fieldList.map((f) => [f.id, f]));
  const filters = (config.filters || []).filter((f) => fields.has(f.field) && (!OPS[f.op]?.needsValue || (f.value ?? '') !== ''));
  const words = search.trim().toLowerCase();
  let out = rows.filter((row) => {
    if (filters.length) {
      const results = filters.map((f) => passes(row, f, fields, ctx));
      if (config.match === 'or' ? !results.some(Boolean) : !results.every(Boolean)) return false;
    }
    if (words) return fieldList.some((f) => textOf(f, cellValue(row, f), ctx).toLowerCase().includes(words));
    return true;
  });
  const sorts = (config.sorts || []).filter((s) => fields.has(s.field));
  if (sorts.length) {
    out = [...out].sort((a, b) => {
      for (const s of sorts) {
        const field = fields.get(s.field)!;
        const va = cellValue(a, field);
        const vb = cellValue(b, field);
        if (isEmpty(va) && isEmpty(vb)) continue;
        if (isEmpty(va)) return 1;
        if (isEmpty(vb)) return -1;
        const x = field.type === 'number' || field.type === 'date' || field.type === 'created_at' || field.type === 'edited_at' || field.type === 'checkbox'
          ? cmpValue(field, va) : textOf(field, va, ctx).toLowerCase();
        const y = field.type === 'number' || field.type === 'date' || field.type === 'created_at' || field.type === 'edited_at' || field.type === 'checkbox'
          ? cmpValue(field, vb) : textOf(field, vb, ctx).toLowerCase();
        if (x < y) return s.dir === 'asc' ? -1 : 1;
        if (x > y) return s.dir === 'asc' ? 1 : -1;
      }
      return a.position - b.position;
    });
  }
  return out;
}

// The text field used as a row's title (first text field, else the first field)
export const titleField = (fields: Field[]) => fields.find((f) => f.type === 'text') || fields[0];
export const rowTitle = (row: Row, fields: Field[], ctx: Ctx) => {
  const f = titleField(fields);
  return (f && textOf(f, cellValue(row, f), ctx)) || 'Untitled';
};

// ---------- CSV ----------

const csvCell = (text: string) => (/[",\n\r]/.test(text) || /^[=+\-@]/.test(text) ? `"${(/^[=+\-@]/.test(text) ? `'${text}` : text).replace(/"/g, '""')}"` : text);

export function toCsv(rows: Row[], fields: Field[], ctx: Ctx): string {
  const head = fields.map((f) => csvCell(f.name)).join(',');
  const body = rows.map((row) => fields.map((f) => {
    const v = cellValue(row, f);
    const text = f.type === 'number' ? (isEmpty(v) ? '' : String(v)) : f.type === 'date' ? String(v || '') : textOf(f, v, ctx);
    return csvCell(text);
  }).join(','));
  return [head, ...body].join('\r\n');
}

export function parseCsv(text: string): string[][] {
  const out: string[][] = [];
  let row: string[] = [];
  let cell = '';
  let quoted = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (quoted) {
      if (c === '"' && text[i + 1] === '"') { cell += '"'; i++; } else if (c === '"') quoted = false; else cell += c;
    } else if (c === '"') quoted = true;
    else if (c === ',') { row.push(cell); cell = ''; }
    else if (c === '\n' || c === '\r') {
      if (c === '\r' && text[i + 1] === '\n') i++;
      row.push(cell); out.push(row); row = []; cell = '';
    } else cell += c;
  }
  if (cell !== '' || row.length) { row.push(cell); out.push(row); }
  return out.filter((r) => r.some((c) => c.trim() !== ''));
}

// Turn one CSV cell into a stored value for a field. Unknown choices are skipped; people match by email.
export function fromCsv(field: Field, text: string, emails: Map<string, string>): any {
  const t = text.trim();
  if (!t) return undefined;
  switch (field.type) {
    case 'number': { const n = Number(t.replace(/[^0-9.\-]/g, '')); return Number.isFinite(n) ? n : undefined; }
    case 'date': { const d = new Date(t); return Number.isNaN(d.getTime()) ? undefined : d.toISOString().slice(0, 10); }
    case 'checkbox': return /^(yes|true|1|y|x|done)$/i.test(t);
    case 'select': case 'status': return field.options.choices?.find((c) => c.label.toLowerCase() === t.toLowerCase())?.id;
    case 'multi_select': {
      const ids = t.split(/[;,]/).map((p) => field.options.choices?.find((c) => c.label.toLowerCase() === p.trim().toLowerCase())?.id).filter(Boolean);
      return ids.length ? ids : undefined;
    }
    case 'person': return emails.get(t.toLowerCase());
    case 'page': case 'erp': return isUuid(t) ? t : undefined;
    default: return AUTO_TYPES.includes(field.type) ? undefined : t.slice(0, 5000);
  }
}

// ---------- showing a value ----------

export function Chip({ choice }: { choice?: Choice }) {
  if (!choice) return null;
  return <span style={{ background: COLORS[choice.color] || COLORS.grey, color: '#111827', borderRadius: 4, padding: '1px 6px', fontSize: 12, whiteSpace: 'nowrap' }}>{choice.label}</span>;
}

export function CellView({ field, value, ctx, onOpenPage }: { field: Field; value: any; ctx: Ctx; onOpenPage?: (id: string) => void }) {
  if (isEmpty(value)) return <span className="muted" aria-label="Empty"> </span>;
  switch (field.type) {
    case 'select': case 'status': return <Chip choice={field.options.choices?.find((c) => c.id === value)} />;
    case 'multi_select':
      return <span style={{ display: 'inline-flex', gap: 4, flexWrap: 'wrap' }}>{(value as string[]).map((id) => <Chip key={id} choice={field.options.choices?.find((c) => c.id === id)} />)}</span>;
    case 'checkbox': return <span aria-label={value ? 'Ticked' : 'Not ticked'}>{value ? '☑' : '☐'}</span>;
    case 'url': return /^https?:\/\//i.test(String(value))
      ? <a href={String(value)} target="_blank" rel="noopener noreferrer" onClick={(e) => e.stopPropagation()}>{String(value).replace(/^https?:\/\//i, '').slice(0, 60)}</a>
      : <span>{String(value)}</span>;
    case 'email': return <a href={`mailto:${String(value)}`} onClick={(e) => e.stopPropagation()}>{String(value)}</a>;
    case 'number': return <span style={{ fontVariantNumeric: 'tabular-nums' }}>{formatNumber(field, value)}</span>;
    case 'page': {
      const page = ctx.pages[String(value)];
      if (!page) return <span className="muted">Page not available</span>;
      return <button type="button" className="small" onClick={(e) => { e.stopPropagation(); onOpenPage?.(String(value)); }}>{page.icon} {page.title}</button>;
    }
    case 'erp': {
      const name = ctx.erp[String(value)];
      if (name === 'denied') return <span className="muted">You don’t have access to this</span>;
      if (!name) return <span className="muted">Record not found</span>;
      return <span>{name}</span>;
    }
    default: return <span>{textOf(field, value, ctx)}</span>;
  }
}

// ---------- editing a value ----------

type Member = { id: string; email: string };
type Hit = { id: string; label: string; sub?: string };

export function CellEditor({ field, value, members, onChange, onDone, autoFocus }: {
  field: Field; value: any; members: Member[]; onChange: (value: any, meta?: { label?: string; page?: { title: string; icon: string } }) => void;
  onDone?: () => void; autoFocus?: boolean;
}) {
  const [draft, setDraft] = useState<string>(value === undefined || value === null ? '' : String(value));
  useEffect(() => { setDraft(value === undefined || value === null ? '' : String(value)); }, [value]);
  const commit = (v: any) => { onChange(v); onDone?.(); };
  const keys = (e: KeyboardEvent<HTMLInputElement>) => {
    if (e.key === 'Enter') { e.preventDefault(); (e.target as HTMLInputElement).blur(); }
    if (e.key === 'Escape') { setDraft(value ?? ''); onDone?.(); }
  };
  const label = `Edit ${field.name}`;
  switch (field.type) {
    case 'checkbox':
      return <input type="checkbox" aria-label={label} checked={value === true} onChange={(e) => commit(e.target.checked)} />;
    case 'select': case 'status':
      return (
        <select aria-label={label} autoFocus={autoFocus} value={value || ''} onChange={(e) => commit(e.target.value || null)} onBlur={onDone}>
          <option value="">—</option>
          {(field.options.choices || []).map((c) => <option key={c.id} value={c.id}>{c.label}</option>)}
        </select>
      );
    case 'multi_select': {
      const on = new Set<string>(Array.isArray(value) ? value : []);
      return (
        <fieldset style={{ border: 0, padding: 0, margin: 0, display: 'flex', gap: 8, flexWrap: 'wrap' }} aria-label={label}>
          {(field.options.choices || []).map((c) => (
            <label key={c.id} style={{ display: 'inline-flex', gap: 4, alignItems: 'center', fontWeight: 400 }}>
              <input type="checkbox" checked={on.has(c.id)} onChange={(e) => {
                const next = new Set(on); if (e.target.checked) next.add(c.id); else next.delete(c.id);
                onChange(Array.from(next));
              }} /><Chip choice={c} />
            </label>
          ))}
          {onDone && <button type="button" className="small" onClick={onDone}>Done</button>}
        </fieldset>
      );
    }
    case 'person':
      return (
        <select aria-label={label} autoFocus={autoFocus} value={value || ''} onChange={(e) => commit(e.target.value || null)} onBlur={onDone}>
          <option value="">Nobody</option>
          {members.map((m) => <option key={m.id} value={m.id}>{m.email}</option>)}
        </select>
      );
    case 'date':
      return <input type="date" aria-label={label} autoFocus={autoFocus} value={draft.slice(0, 10)} onChange={(e) => setDraft(e.target.value)}
        onBlur={() => { if (draft !== (value || '')) onChange(draft || null); onDone?.(); }} onKeyDown={keys} />;
    case 'number':
      return <input type="number" step="any" aria-label={label} autoFocus={autoFocus} value={draft} onChange={(e) => setDraft(e.target.value)}
        onBlur={() => { const n = draft.trim() === '' ? null : Number(draft); if (n === null || Number.isFinite(n)) { if (n !== (value ?? null)) onChange(n); } onDone?.(); }} onKeyDown={keys} />;
    case 'page': return <RecordSearch label={label} kind="page" onPick={(hit) => { onChange(hit.id, { page: { title: hit.label, icon: hit.sub || '' } }); onDone?.(); }} onClear={value ? () => commit(null) : undefined} onCancel={onDone} />;
    case 'erp': return <RecordSearch label={label} kind={field.options.record || 'customer'} onPick={(hit) => { onChange(hit.id, { label: hit.label }); onDone?.(); }} onClear={value ? () => commit(null) : undefined} onCancel={onDone} />;
    default:
      return <input type={field.type === 'email' ? 'email' : field.type === 'url' ? 'url' : 'text'} aria-label={label} autoFocus={autoFocus} maxLength={5000}
        value={draft} onChange={(e) => setDraft(e.target.value)} onKeyDown={keys}
        onBlur={() => { if (draft !== (value ?? '')) onChange(draft.trim() === '' ? null : draft); onDone?.(); }} />;
  }
}

// Search knowledge base pages or ERP records (ERP search checks module access on the server, 8476)
function RecordSearch({ label, kind, onPick, onClear, onCancel }: {
  label: string; kind: 'page' | ErpKind; onPick: (hit: Hit) => void; onClear?: () => void; onCancel?: () => void;
}) {
  const [term, setTerm] = useState('');
  const [hits, setHits] = useState<Hit[]>([]);
  const [error, setError] = useState('');
  useEffect(() => {
    let live = true;
    const timer = setTimeout(async () => {
      try {
        const found = kind === 'page'
          ? (await select<{ id: string; title: string; icon: string }>('kb_pages', 'id,title,icon', (q) => {
              const like = term.trim().replace(/[%_\\,()]/g, ' ');
              const base = q.is('deleted_at', null).order('title').limit(8);
              return like ? base.ilike('title', `%${like}%`) : base;
            })).map((p) => ({ id: p.id, label: p.title, sub: p.icon }))
          : await rpc<Hit[]>('docs', 'kb_embed_search', { p_type: kind, p_q: term });
        if (live) { setHits(found || []); setError(''); }
      } catch (err: any) {
        if (live) { setHits([]); setError(err.message); }
      }
    }, 200);
    return () => { live = false; clearTimeout(timer); };
  }, [term, kind]);
  return (
    <div style={{ display: 'grid', gap: 4, minWidth: 220 }}>
      <input autoFocus aria-label={label} placeholder={kind === 'page' ? 'Search pages' : `Search ${kind}s`} value={term}
        onChange={(e) => setTerm(e.target.value)} onKeyDown={(e) => { if (e.key === 'Escape') onCancel?.(); }} />
      {error && <span className="muted" role="alert">{error}</span>}
      <ul role="listbox" aria-label="Results" style={{ listStyle: 'none', margin: 0, padding: 0, maxHeight: 180, overflow: 'auto' }}>
        {hits.map((h) => (
          <li key={h.id} role="option" aria-selected={false}>
            <button type="button" className="small" style={{ width: '100%', textAlign: 'left' }} onMouseDown={(e) => e.preventDefault()} onClick={() => onPick(h)}>
              {h.label}{h.sub && kind !== 'page' ? <span className="muted"> · {h.sub}</span> : null}
            </button>
          </li>
        ))}
      </ul>
      <div style={{ display: 'flex', gap: 6 }}>
        {onClear && <button type="button" className="small" onClick={onClear}>Clear</button>}
        {onCancel && <button type="button" className="small" onClick={onCancel}>Cancel</button>}
      </div>
    </div>
  );
}
