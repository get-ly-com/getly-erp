// kb-database (8479): Notion / Confluence style databases inside the knowledge base.
// A database is a KB page of kind 'database'. Fields, rows and saved views live in docs.kb_db_* and are read and
// changed only through docs.kb_db_* functions, which check page read rights and page edit rights.
// Views: table (inline editing, footer totals), board (drag between columns), calendar, list, gallery.
import type React from 'react';
import { DragEvent, RefObject, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import { createRoot } from 'react-dom/client';
import Drawer from '@/components/Drawer';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { formatDate, isUuid } from '@/lib/api';
import { rpc } from '@/lib/db';
import {
  CellEditor, CellView, Chip, Ctx, Field, Row, View, ViewConfig, ViewType, applyView, cellValue, formatNumber, hasChoices, isAuto,
  rowTitle, toCsv
} from '@/components/KbDatabaseCells';
import { CsvImport, FieldEditor, FieldsPanel, FilterEditor, Pop, SortEditor } from '@/components/KbDatabaseTools';
import { databaseHtml } from '@/components/KbDatabaseHtml';

type Member = { id: string; email: string; is_me?: boolean };
type Data = {
  page: { id: string; title: string; icon: string; updated_at: string; archived: boolean };
  can_edit: boolean; fields: Field[]; views: View[]; rows: Row[]; total: number;
  pages: Ctx['pages']; erp: Ctx['erp']; limits: { fields: number; rows: number; views: number };
};

const VIEW_TYPES: { value: ViewType; label: string }[] = [
  { value: 'table', label: 'Table' }, { value: 'board', label: 'Board' }, { value: 'calendar', label: 'Calendar' },
  { value: 'list', label: 'List' }, { value: 'gallery', label: 'Gallery' }
];
const cell: React.CSSProperties = { padding: '4px 8px', borderBottom: '1px solid var(--border, #e5e7eb)', verticalAlign: 'top', textAlign: 'left' };
const card: React.CSSProperties = { border: '1px solid var(--border, #e5e7eb)', borderRadius: 8, padding: 8, background: 'var(--surface, #fff)', textAlign: 'left', display: 'grid', gap: 4, cursor: 'pointer' };

function download(name: string, text: string) {
  const url = URL.createObjectURL(new Blob(['﻿', text], { type: 'text/csv;charset=utf-8' }));
  const a = document.createElement('a');
  a.href = url; a.download = name; a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

// ---------- the database ----------

export default function KbDatabase({ pageId, viewId, embedded, onOpenPage }: {
  pageId: string; viewId?: string; embedded?: boolean; onOpenPage?: (id: string) => void;
}) {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [members, setMembers] = useState<Member[]>([]);
  const [viewIdState, setViewId] = useState(viewId || '');
  const [local, setLocal] = useState<Record<string, ViewConfig>>({});
  const [search, setSearch] = useState('');
  const [openRow, setOpenRow] = useState<string | null>(null);
  const [fieldEdit, setFieldEdit] = useState<Field | null | undefined>(undefined);
  const [importing, setImporting] = useState(false);
  const saveTimer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);

  const load = useCallback(async () => {
    try {
      const next = await rpc<Data>('docs', 'kb_db_get', { p_page: pageId });
      setData(next);
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [pageId]);

  useEffect(() => { load(); }, [load]);
  useEffect(() => { rpc<Member[]>('docs', 'members').then(setMembers).catch(() => setMembers([])); }, []);
  // Others may have changed it: read it again when the tab gets focus
  useEffect(() => {
    const onFocus = () => { if (document.visibilityState === 'visible') load(); };
    window.addEventListener('focus', onFocus);
    return () => window.removeEventListener('focus', onFocus);
  }, [load]);

  const ctx: Ctx = useMemo(() => ({
    members: new Map(members.map((m) => [m.id, m.is_me ? 'You' : m.email])),
    pages: data?.pages || {}, erp: data?.erp || {}
  }), [members, data]);

  if (error && !data) return <p role="alert" className="muted">{error === 'That page was not found' ? 'This database isn’t available to you.' : error}</p>;
  if (!data) return <p className="muted" aria-busy="true">Loading database…</p>;

  const canEdit = data.can_edit && !embedded;
  const view = data.views.find((v) => v.id === viewIdState) || data.views[0];
  const config: ViewConfig = (view && local[view.id]) || view?.config || {};
  const visible = data.fields.filter((f) => !(config.hidden || []).includes(f.id));
  const shown = applyView(data.rows, config, data.fields, ctx, search);

  const setConfig = (next: ViewConfig) => {
    if (!view) return;
    setLocal((m) => ({ ...m, [view.id]: next }));
    if (!data.can_edit || embedded) return; // readers keep their filters for this visit only
    clearTimeout(saveTimer.current);
    saveTimer.current = setTimeout(() => {
      rpc<View>('docs', 'kb_db_view_save', { p_page: pageId, p_view: view.id, p_name: view.name, p_type: view.type, p_config: next })
        .then((saved) => setData((d) => d && { ...d, views: d.views.map((v) => (v.id === saved.id ? saved : v)) }))
        .catch((err) => toast.error('View not saved', { detail: err.message }));
    }, 600);
  };

  const patchRow = (row: Row) => setData((d) => d && { ...d, rows: d.rows.map((r) => (r.id === row.id ? row : r)) });

  // Save one value. Uses the row's updated_at so a change by someone else is not overwritten.
  const saveValue = async (row: Row, field: Field, value: any, meta?: { label?: string; page?: { title: string; icon: string } }) => {
    if (meta?.label) setData((d) => d && { ...d, erp: { ...d.erp, [value]: meta.label! } });
    if (meta?.page) setData((d) => d && { ...d, pages: { ...d.pages, [value]: meta.page! } });
    const before = row;
    patchRow({ ...row, values: { ...row.values, [field.id]: value } });
    try {
      const saved = await rpc<Row & { conflict?: boolean; changed_by?: string }>('docs', 'kb_db_row_save',
        { p_page: pageId, p_row: row.id, p_values: { [field.id]: value }, p_base: row.updated_at });
      if (saved.conflict) {
        toast.error('Not saved: changed by someone else', { detail: `${saved.changed_by} changed this row after you opened it. Their version is shown now; make your change again.` });
      }
      patchRow(saved);
    } catch (err: any) {
      patchRow(before);
      toast.error('Not saved', { detail: err.message });
    }
  };

  const addRow = async (values: Record<string, any> = {}) => {
    try {
      const row = await rpc<Row>('docs', 'kb_db_row_save', { p_page: pageId, p_row: null, p_values: values });
      setData((d) => d && { ...d, rows: [...d.rows, row], total: d.total + 1 });
      return row;
    } catch (err: any) { toast.error('Row not added', { detail: err.message }); return null; }
  };

  const deleteRows = async (ids: string[]) => {
    if (!window.confirm(ids.length === 1 ? 'Delete this row?' : `Delete ${ids.length} rows?`)) return;
    try {
      await rpc('docs', 'kb_db_rows_delete', { p_page: pageId, p_rows: ids });
      setData((d) => d && { ...d, rows: d.rows.filter((r) => !ids.includes(r.id)), total: d.total - ids.length });
      setOpenRow(null);
      toast.success(ids.length === 1 ? 'Row deleted' : `${ids.length} rows deleted`);
    } catch (err: any) { toast.error('Not deleted', { detail: err.message }); }
  };

  const moveField = async (id: string, by: -1 | 1) => {
    const ids = data.fields.map((f) => f.id);
    const i = ids.indexOf(id);
    const j = i + by;
    if (j < 0 || j >= ids.length) return;
    [ids[i], ids[j]] = [ids[j], ids[i]];
    setData((d) => d && { ...d, fields: ids.map((x) => d.fields.find((f) => f.id === x)!) });
    try { await rpc('docs', 'kb_db_fields_order', { p_page: pageId, p_ids: ids }); } catch (err: any) { toast.error(err.message); load(); }
  };

  const addView = async (type: ViewType) => {
    const groupBy = data.fields.find(hasChoices)?.id;
    const dateField = data.fields.find((f) => f.type === 'date')?.id;
    try {
      const v = await rpc<View>('docs', 'kb_db_view_save', {
        p_page: pageId, p_view: null, p_name: VIEW_TYPES.find((t) => t.value === type)!.label, p_type: type,
        p_config: type === 'board' ? { group_by: groupBy } : type === 'calendar' ? { date_field: dateField } : {}
      });
      setData((d) => d && { ...d, views: [...d.views, v] });
      setViewId(v.id);
    } catch (err: any) { toast.error('View not added', { detail: err.message }); }
  };

  const renameView = async () => {
    if (!view) return;
    const name = window.prompt('View name', view.name);
    if (!name || !name.trim()) return;
    try {
      const v = await rpc<View>('docs', 'kb_db_view_save', { p_page: pageId, p_view: view.id, p_name: name, p_type: view.type, p_config: config });
      setData((d) => d && { ...d, views: d.views.map((x) => (x.id === v.id ? v : x)) });
    } catch (err: any) { toast.error(err.message); }
  };

  const deleteView = async () => {
    if (!view || !window.confirm(`Delete the view “${view.name}”? Rows are not deleted.`)) return;
    try {
      await rpc('docs', 'kb_db_view_delete', { p_page: pageId, p_view: view.id });
      setData((d) => d && { ...d, views: d.views.filter((x) => x.id !== view.id) });
      setViewId('');
    } catch (err: any) { toast.error(err.message); }
  };

  const row = openRow ? data.rows.find((r) => r.id === openRow) || null : null;
  const viewProps = { rows: shown, fields: visible, allFields: data.fields, config, ctx, canEdit, members, onOpen: setOpenRow, onSave: saveValue, onAdd: addRow, onOpenPage, setConfig };

  return (
    <div className="stack" style={{ gap: 8 }}>
      {/* views and tools */}
      <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', alignItems: 'center' }}>
        {!embedded && (
          <div role="tablist" aria-label="Views" style={{ display: 'flex', gap: 4, flexWrap: 'wrap' }}>
            {data.views.map((v) => (
              <button key={v.id} type="button" role="tab" className={`small ${v.id === view?.id ? 'primary' : ''}`} aria-selected={v.id === view?.id}
                onClick={() => setViewId(v.id)}>{v.name}</button>
            ))}
            {canEdit && data.views.length < data.limits.views && (
              <Pop label="+ View">{(close) => VIEW_TYPES.map((t) => <button key={t.value} type="button" className="small" onClick={() => { close(); addView(t.value); }}>{t.label}</button>)}</Pop>
            )}
          </div>
        )}
        <span style={{ flex: 1 }} />
        <input type="search" aria-label="Search this database" placeholder="Search" value={search} onChange={(e) => setSearch(e.target.value)} style={{ width: 160 }} />
        <Pop label="Filter" count={(config.filters || []).length}>{() => <FilterEditor config={config} fields={data.fields} members={members} onChange={setConfig} />}</Pop>
        <Pop label="Sort" count={(config.sorts || []).length}>{() => <SortEditor config={config} fields={data.fields} onChange={setConfig} />}</Pop>
        {view && (view.type === 'board' || view.type === 'calendar') && (
          <ViewSettings view={view} config={config} fields={data.fields} onChange={setConfig} />
        )}
        {!embedded && (
          <Pop label="Fields">{() => <FieldsPanel config={config} fields={data.fields} canEdit={canEdit} onChange={setConfig}
            onEdit={(f) => setFieldEdit(f)} onAdd={() => setFieldEdit(null)} onMove={moveField} />}</Pop>
        )}
        {!embedded && (
          <Pop label="More">{(close) => (
            <>
              <button type="button" className="small" onClick={() => { close(); download(`${data.page.title || 'database'}.csv`, toCsv(shown, visible, ctx)); }}>Export this view as CSV</button>
              {canEdit && <button type="button" className="small" onClick={() => { close(); setImporting(true); }}>Import a CSV file</button>}
              {canEdit && view && <button type="button" className="small" onClick={() => { close(); renameView(); }}>Rename this view</button>}
              {canEdit && data.views.length > 1 && <button type="button" className="small danger" onClick={() => { close(); deleteView(); }}>Delete this view</button>}
            </>
          )}</Pop>
        )}
        {canEdit && <button type="button" className="small primary" onClick={async () => { const r = await addRow(); if (r) setOpenRow(r.id); }}>New row</button>}
      </div>
      {embedded && <div className="muted" style={{ fontSize: 12 }}>{data.page.icon} {data.page.title}{view ? ` · ${view.name}` : ''}{onOpenPage ? <> · <button type="button" className="small" onClick={() => onOpenPage(pageId)}>Open database</button></> : null}</div>}
      {!data.can_edit && !embedded && <p className="muted" style={{ margin: 0, fontSize: 12 }}>You can read this database. Ask an editor or the page owner if you need to change it.</p>}
      {data.total > data.rows.length && <p className="muted" role="note">Showing the first {data.rows.length} of {data.total} rows.</p>}
      {(config.filters || []).length > 0 || search ? <p className="muted" style={{ margin: 0, fontSize: 12 }} role="status">{shown.length} of {data.rows.length} rows match</p> : null}

      {!view ? <p className="muted">This database has no views.</p>
        : view.type === 'board' ? <BoardView {...viewProps} />
          : view.type === 'calendar' ? <CalendarView {...viewProps} />
            : view.type === 'list' ? <ListView {...viewProps} />
              : view.type === 'gallery' ? <GalleryView {...viewProps} />
                : <TableView {...viewProps} onDelete={deleteRows} />}

      {row && (
        <RowPanel row={row} fields={data.fields} ctx={ctx} canEdit={canEdit} members={members} pageId={pageId}
          onSave={saveValue} onClose={() => setOpenRow(null)} onDelete={() => deleteRows([row.id])} onOpenPage={onOpenPage}
          onLinked={(id) => { patchRow({ ...row, row_page_id: id }); setData((d) => d && { ...d, pages: { ...d.pages, [id]: { title: rowTitle(row, d.fields, ctx), icon: '' } } }); }} />
      )}
      {fieldEdit !== undefined && (
        <FieldEditor pageId={pageId} field={fieldEdit} onClose={() => setFieldEdit(undefined)}
          onSaved={() => { setFieldEdit(undefined); load(); }}
          onDeleted={() => { setFieldEdit(undefined); load(); }} />
      )}
      {importing && (
        <CsvImport pageId={pageId} fields={data.fields} members={members} room={data.limits.rows - data.total}
          onClose={() => setImporting(false)} onDone={() => { setImporting(false); load(); }} />
      )}
    </div>
  );
}

type ViewProps = {
  rows: Row[]; fields: Field[]; allFields: Field[]; config: ViewConfig; ctx: Ctx; canEdit: boolean; members: Member[];
  onOpen: (id: string) => void; onSave: (row: Row, field: Field, value: any, meta?: any) => void;
  onAdd: (values?: Record<string, any>) => Promise<Row | null>; onOpenPage?: (id: string) => void; setConfig: (c: ViewConfig) => void;
};

function ViewSettings({ view, config, fields, onChange }: { view: View; config: ViewConfig; fields: Field[]; onChange: (c: ViewConfig) => void }) {
  return (
    <Pop label={view.type === 'board' ? 'Group by' : 'Date field'}>{() => view.type === 'board' ? (
      <label>Columns come from
        <select value={config.group_by || ''} onChange={(e) => onChange({ ...config, group_by: e.target.value })}>
          <option value="">Choose a field</option>
          {fields.filter((f) => f.type === 'select' || f.type === 'status').map((f) => <option key={f.id} value={f.id}>{f.name}</option>)}
        </select>
      </label>
    ) : (
      <label>Place rows by
        <select value={config.date_field || ''} onChange={(e) => onChange({ ...config, date_field: e.target.value })}>
          <option value="">Choose a field</option>
          {fields.filter((f) => f.type === 'date' || f.type === 'created_at' || f.type === 'edited_at').map((f) => <option key={f.id} value={f.id}>{f.name}</option>)}
        </select>
      </label>
    )}</Pop>
  );
}

// ---------- table ----------

function TableView({ rows, fields, ctx, canEdit, members, onOpen, onSave, onAdd, onOpenPage, onDelete }: ViewProps & { onDelete: (ids: string[]) => void }) {
  const [editing, setEditing] = useState<string | null>(null);
  const [picked, setPicked] = useState<Set<string>>(new Set());
  useEffect(() => { setPicked((p) => new Set(Array.from(p).filter((id) => rows.some((r) => r.id === id)))); }, [rows]);
  const totals = fields.map((f) => {
    if (f.type === 'number') return `Sum ${formatNumber(f, rows.reduce((s, r) => s + (Number(cellValue(r, f)) || 0), 0))}`;
    if (f.type === 'checkbox') return `${rows.filter((r) => cellValue(r, f) === true).length} ticked`;
    const filled = rows.filter((r) => { const v = cellValue(r, f); return v !== undefined && v !== null && v !== '' && !(Array.isArray(v) && !v.length); }).length;
    return `${filled} filled`;
  });
  return (
    <div style={{ overflowX: 'auto' }}>
      {canEdit && picked.size > 0 && (
        <div style={{ display: 'flex', gap: 8, alignItems: 'center', marginBottom: 6 }}>
          <span>{picked.size} selected</span>
          <button type="button" className="small danger" onClick={() => onDelete(Array.from(picked))}>Delete selected</button>
        </div>
      )}
      <table style={{ borderCollapse: 'collapse', width: '100%', fontSize: 14 }}>
        <thead>
          <tr>
            {canEdit && <th style={{ ...cell, width: 28 }}><span className="sr-only">Select</span></th>}
            {fields.map((f) => <th key={f.id} scope="col" style={{ ...cell, whiteSpace: 'nowrap', fontWeight: 600 }}>{f.name}</th>)}
            <th style={{ ...cell, width: 60 }}><span className="sr-only">Open</span></th>
          </tr>
        </thead>
        <tbody>
          {rows.length === 0 && <tr><td style={cell} colSpan={fields.length + 2} className="muted">No rows{canEdit ? '. Press New row to add one.' : '.'}</td></tr>}
          {rows.map((row) => (
            <tr key={row.id}>
              {canEdit && <td style={cell}><input type="checkbox" aria-label="Select row" checked={picked.has(row.id)}
                onChange={(e) => { const next = new Set(picked); if (e.target.checked) next.add(row.id); else next.delete(row.id); setPicked(next); }} /></td>}
              {fields.map((f) => {
                const key = `${row.id}:${f.id}`;
                const editable = canEdit && !isAuto(f);
                const value = cellValue(row, f);
                return (
                  <td key={f.id} style={{ ...cell, minWidth: 120, cursor: editable ? 'text' : undefined }}
                    onClick={() => { if (editable && f.type !== 'checkbox') setEditing(key); }}>
                    {editable && (editing === key || f.type === 'checkbox')
                      ? <CellEditor field={f} value={value} members={members} autoFocus onChange={(v, meta) => onSave(row, f, v, meta)} onDone={() => setEditing(null)} />
                      : <CellView field={f} value={value} ctx={ctx} onOpenPage={onOpenPage} />}
                  </td>
                );
              })}
              <td style={cell}><button type="button" className="small" aria-label={`Open ${rowTitle(row, fields, ctx)}`} onClick={() => onOpen(row.id)}>Open</button></td>
            </tr>
          ))}
        </tbody>
        <tfoot>
          <tr>
            {canEdit && <td style={cell} />}
            {fields.map((f, i) => <td key={f.id} style={{ ...cell, fontSize: 12 }} className="muted">{i === 0 ? `${rows.length} rows · ` : ''}{totals[i]}</td>)}
            <td style={cell} />
          </tr>
        </tfoot>
      </table>
      {canEdit && <button type="button" className="small" style={{ marginTop: 6 }} onClick={() => onAdd()}>+ Add a row</button>}
    </div>
  );
}

// ---------- board ----------

function BoardView({ rows, fields, allFields, config, ctx, canEdit, onOpen, onSave, onAdd }: ViewProps) {
  const group = allFields.find((f) => f.id === config.group_by && (f.type === 'select' || f.type === 'status'));
  const [over, setOver] = useState<string | null>(null);
  if (!group) return <p className="muted">Choose a Select or Status field under “Group by” to see the board.</p>;
  const columns = [...(group.options.choices || []).map((c) => ({ id: c.id, choice: c })), { id: '', choice: undefined }];
  const drop = (e: DragEvent, col: string) => {
    e.preventDefault(); setOver(null);
    const row = rows.find((r) => r.id === e.dataTransfer.getData('text/kb-row'));
    if (row && (row.values[group.id] || '') !== col) onSave(row, group, col || null);
  };
  const shownFields = fields.filter((f) => f.id !== group.id).slice(0, 4);
  return (
    <div style={{ display: 'flex', gap: 12, overflowX: 'auto', alignItems: 'flex-start' }}>
      {columns.map((col) => {
        const items = rows.filter((r) => (r.values[group.id] || '') === col.id);
        return (
          <section key={col.id || 'none'} aria-label={col.choice?.label || `No ${group.name}`}
            onDragOver={canEdit ? (e) => { e.preventDefault(); setOver(col.id); } : undefined} onDragLeave={() => setOver(null)}
            onDrop={canEdit ? (e) => drop(e, col.id) : undefined}
            style={{ minWidth: 240, flex: '0 0 240px', display: 'grid', gap: 8, padding: 8, borderRadius: 8, background: over === col.id ? 'var(--hover, #f3f4f6)' : 'var(--subtle, #f9fafb)' }}>
            <header style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
              {col.choice ? <Chip choice={col.choice} /> : <span className="muted">No {group.name}</span>}<span className="muted">{items.length}</span>
            </header>
            {items.map((row) => (
              <div key={row.id} role="button" tabIndex={0} draggable={canEdit} style={card}
                onDragStart={(e) => e.dataTransfer.setData('text/kb-row', row.id)}
                onClick={() => onOpen(row.id)} onKeyDown={(e) => { if (e.key === 'Enter') onOpen(row.id); }}>
                <strong>{rowTitle(row, allFields, ctx)}</strong>
                {shownFields.slice(1).map((f) => { const v = cellValue(row, f); return v === undefined || v === null || v === '' ? null : <span key={f.id} style={{ fontSize: 12 }}><CellView field={f} value={v} ctx={ctx} /></span>; })}
              </div>
            ))}
            {canEdit && <button type="button" className="small" onClick={async () => { const r = await onAdd(col.id ? { [group.id]: col.id } : {}); if (r) onOpen(r.id); }}>+ New</button>}
          </section>
        );
      })}
    </div>
  );
}

// ---------- calendar ----------

const iso = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;

function CalendarView({ rows, allFields, config, ctx, canEdit, onOpen, onSave, onAdd }: ViewProps) {
  const dateField = allFields.find((f) => f.id === config.date_field && (f.type === 'date' || f.type === 'created_at' || f.type === 'edited_at'));
  const [month, setMonth] = useState(() => { const d = new Date(); return new Date(d.getFullYear(), d.getMonth(), 1); });
  if (!dateField) return <p className="muted">Choose a date field under “Date field” to see the calendar.</p>;
  const start = new Date(month); start.setDate(1 - ((month.getDay() + 6) % 7)); // weeks start on Monday
  const days = Array.from({ length: 42 }, (_, i) => { const d = new Date(start); d.setDate(start.getDate() + i); return d; });
  const byDay = new Map<string, Row[]>();
  rows.forEach((r) => { const v = cellValue(r, dateField); if (v) { const k = String(v).slice(0, 10); byDay.set(k, [...(byDay.get(k) || []), r]); } });
  const undated = rows.filter((r) => !cellValue(r, dateField)).length;
  const movable = canEdit && dateField.type === 'date';
  return (
    <div className="stack" style={{ gap: 6 }}>
      <div style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
        <button type="button" className="small" aria-label="Previous month" onClick={() => setMonth(new Date(month.getFullYear(), month.getMonth() - 1, 1))}>‹</button>
        <strong style={{ minWidth: 140, textAlign: 'center' }}>{month.toLocaleDateString(undefined, { month: 'long', year: 'numeric' })}</strong>
        <button type="button" className="small" aria-label="Next month" onClick={() => setMonth(new Date(month.getFullYear(), month.getMonth() + 1, 1))}>›</button>
        <button type="button" className="small" onClick={() => { const d = new Date(); setMonth(new Date(d.getFullYear(), d.getMonth(), 1)); }}>Today</button>
        {undated > 0 && <span className="muted" style={{ fontSize: 12 }}>{undated} rows have no {dateField.name}</span>}
      </div>
      <div role="grid" aria-label="Calendar" style={{ display: 'grid', gridTemplateColumns: 'repeat(7, minmax(90px, 1fr))', gap: 2 }}>
        {['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'].map((d) => <div key={d} role="columnheader" className="muted" style={{ fontSize: 12, padding: 2 }}>{d}</div>)}
        {days.map((day) => {
          const key = iso(day);
          const items = byDay.get(key) || [];
          return (
            <div key={key} role="gridcell" aria-label={day.toDateString()}
              onDragOver={movable ? (e) => e.preventDefault() : undefined}
              onDrop={movable ? (e) => { e.preventDefault(); const r = rows.find((x) => x.id === e.dataTransfer.getData('text/kb-row')); if (r) onSave(r, dateField, key); } : undefined}
              style={{ minHeight: 84, border: '1px solid var(--border, #e5e7eb)', borderRadius: 4, padding: 4, opacity: day.getMonth() === month.getMonth() ? 1 : 0.5, display: 'grid', alignContent: 'start', gap: 2 }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: 12 }}>
                <span style={{ fontWeight: key === iso(new Date()) ? 700 : 400 }}>{day.getDate()}</span>
                {movable && <button type="button" className="small" aria-label={`Add a row on ${day.toDateString()}`} style={{ padding: '0 4px' }}
                  onClick={async () => { const r = await onAdd({ [dateField.id]: key }); if (r) onOpen(r.id); }}>+</button>}
              </div>
              {items.slice(0, 4).map((r) => (
                <button key={r.id} type="button" className="small" draggable={movable} onDragStart={(e) => e.dataTransfer.setData('text/kb-row', r.id)}
                  style={{ textAlign: 'left', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }} onClick={() => onOpen(r.id)}>{rowTitle(r, allFields, ctx)}</button>
              ))}
              {items.length > 4 && <span className="muted" style={{ fontSize: 12 }}>+{items.length - 4} more</span>}
            </div>
          );
        })}
      </div>
    </div>
  );
}

// ---------- list and gallery ----------

function ListView({ rows, fields, allFields, ctx, onOpen }: ViewProps) {
  if (!rows.length) return <p className="muted">No rows.</p>;
  const extra = fields.slice(1, 4);
  return (
    <ul style={{ listStyle: 'none', margin: 0, padding: 0 }}>
      {rows.map((row) => (
        <li key={row.id} style={{ borderBottom: '1px solid var(--border, #e5e7eb)' }}>
          <button type="button" onClick={() => onOpen(row.id)} style={{ width: '100%', display: 'flex', gap: 12, alignItems: 'center', background: 'none', border: 0, padding: '8px 4px', textAlign: 'left', cursor: 'pointer' }}>
            <strong style={{ flex: 1 }}>{rowTitle(row, allFields, ctx)}</strong>
            {extra.map((f) => <span key={f.id} style={{ fontSize: 13 }}><CellView field={f} value={cellValue(row, f)} ctx={ctx} /></span>)}
          </button>
        </li>
      ))}
    </ul>
  );
}

function GalleryView({ rows, fields, allFields, ctx, onOpen }: ViewProps) {
  if (!rows.length) return <p className="muted">No rows.</p>;
  return (
    <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(200px, 1fr))', gap: 10 }}>
      {rows.map((row) => (
        <div key={row.id} role="button" tabIndex={0} style={card} onClick={() => onOpen(row.id)} onKeyDown={(e) => { if (e.key === 'Enter') onOpen(row.id); }}>
          <strong>{rowTitle(row, allFields, ctx)}</strong>
          {fields.slice(1, 6).map((f) => (
            <span key={f.id} style={{ fontSize: 12 }}><span className="muted">{f.name}: </span><CellView field={f} value={cellValue(row, f)} ctx={ctx} /></span>
          ))}
        </div>
      ))}
    </div>
  );
}

// ---------- one row in a side panel ----------

function RowPanel({ row, fields, ctx, canEdit, members, pageId, onSave, onClose, onDelete, onOpenPage, onLinked }: {
  row: Row; fields: Field[]; ctx: Ctx; canEdit: boolean; members: Member[]; pageId: string;
  onSave: ViewProps['onSave']; onClose: () => void; onDelete: () => void; onOpenPage?: (id: string) => void; onLinked: (id: string) => void;
}) {
  const [busy, setBusy] = useState(false);
  const openPage = async () => {
    if (row.row_page_id) { onOpenPage?.(row.row_page_id); return; }
    setBusy(true);
    try {
      const id = await rpc<string>('docs', 'kb_db_row_page', { p_page: pageId, p_row: row.id, p_title: rowTitle(row, fields, ctx) });
      onLinked(id);
      toast.success('Page made for this row');
      onOpenPage?.(id);
    } catch (err: any) { toast.error(err.message); } finally { setBusy(false); }
  };
  return (
    <Drawer open title={rowTitle(row, fields, ctx)} subtitle={`Last changed ${formatDate(row.updated_at)}${ctx.members.get(row.updated_by || '') ? ` by ${ctx.members.get(row.updated_by || '')}` : ''}`} onClose={onClose}
      footer={<>
        {(row.row_page_id || canEdit) && onOpenPage && <button type="button" disabled={busy} onClick={openPage}>{row.row_page_id ? 'Open its page' : 'Make a page for long notes'}</button>}
        {canEdit && <button type="button" className="danger" onClick={onDelete}>Delete row</button>}
      </>}>
      <dl style={{ display: 'grid', gridTemplateColumns: 'minmax(110px, 35%) 1fr', gap: '10px 12px', margin: 0 }}>
        {fields.map((f) => (
          <div key={f.id} style={{ display: 'contents' }}>
            <dt className="muted" style={{ fontSize: 13 }}>{f.name}</dt>
            <dd style={{ margin: 0 }}>
              {canEdit && !isAuto(f)
                ? <PanelField field={f} row={row} ctx={ctx} members={members} onSave={onSave} />
                : <CellView field={f} value={cellValue(row, f)} ctx={ctx} onOpenPage={onOpenPage} />}
            </dd>
          </div>
        ))}
      </dl>
    </Drawer>
  );
}

// Text-like fields are always editable in the panel; link fields show the value with a Change button
function PanelField({ field, row, ctx, members, onSave }: { field: Field; row: Row; ctx: Ctx; members: Member[]; onSave: ViewProps['onSave'] }) {
  const [changing, setChanging] = useState(false);
  const value = cellValue(row, field);
  if ((field.type === 'page' || field.type === 'erp') && !changing) {
    return <span style={{ display: 'inline-flex', gap: 6, alignItems: 'center' }}><CellView field={field} value={value} ctx={ctx} /><button type="button" className="small" onClick={() => setChanging(true)}>{value ? 'Change' : 'Choose'}</button></span>;
  }
  return <CellEditor key={row.updated_at} field={field} value={value} members={members}
    onChange={(v, meta) => onSave(row, field, v, meta)} onDone={field.type === 'page' || field.type === 'erp' ? () => setChanging(false) : undefined} />;
}

// ---------- making a database ----------

export const DB_TEMPLATES: { id: string; label: string; icon: string; line: string }[] = [
  { id: 'tasks', label: 'Task tracker', icon: '✅', line: 'Tasks with status, owner, due date and a board.' },
  { id: 'contacts', label: 'Contacts (CRM-lite)', icon: '👥', line: 'People and companies with a stage pipeline.' },
  { id: 'content', label: 'Content calendar', icon: '🗓️', line: 'Posts by publish date, channel and status.' },
  { id: 'meetings', label: 'Meeting log', icon: '📝', line: 'Meetings with date, type and a notes page.' },
  { id: 'blank', label: 'Blank database', icon: '▦', line: 'Start with a name field and add your own.' }
];

export function NewDatabase({ parentId, spaceId, onCreated, onCancel }: {
  parentId: string | null; spaceId: string | null; onCreated: (id: string) => void; onCancel: () => void;
}) {
  const [template, setTemplate] = useState('tasks');
  const [title, setTitle] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const chosen = DB_TEMPLATES.find((t) => t.id === template)!;
  const create = async () => {
    setBusy(true); setError('');
    try {
      const id = await rpc<string>('docs', 'kb_db_create', {
        p_title: title.trim() || chosen.label, p_icon: chosen.icon, p_parent: parentId, p_space: parentId ? null : spaceId, p_template: template
      });
      toast.success('Database made', { detail: title.trim() || chosen.label });
      onCreated(id);
    } catch (err: any) { setError(err.message); } finally { setBusy(false); }
  };
  return (
    <div className="card stack">
      <h2 style={{ margin: 0 }}>New database</h2>
      <p className="muted" style={{ margin: 0 }}>A table of rows you can filter, sort and see as a board or calendar.</p>
      <div role="radiogroup" aria-label="Start from" style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(200px, 1fr))', gap: 8 }}>
        {DB_TEMPLATES.map((t) => (
          <button key={t.id} type="button" role="radio" aria-checked={template === t.id} onClick={() => setTemplate(t.id)}
            style={{ ...card, borderColor: template === t.id ? 'var(--primary, #2563eb)' : undefined, borderWidth: template === t.id ? 2 : 1 }}>
            <strong>{t.icon} {t.label}</strong><span className="muted" style={{ fontSize: 13 }}>{t.line}</span>
          </button>
        ))}
      </div>
      <label>Name<input maxLength={200} value={title} placeholder={chosen.label} onChange={(e) => setTitle(e.target.value)} /></label>
      {error && <p role="alert" style={{ color: 'var(--danger, #b91c1c)', margin: 0 }}>{error}</p>}
      <div className="form-actions">
        <button type="button" className="primary" disabled={busy} onClick={create}>{busy ? 'Making…' : 'Make database'}</button>
        <button type="button" onClick={onCancel}>Cancel</button>
      </div>
    </div>
  );
}

// ---------- databases embedded in a normal page ----------

const MAX_DB_EMBEDS = 10;

// Finds <div data-kb-database> placeholders inside `root` and shows the live, read-only view in each
export function KbDatabaseLive({ root, html, onOpenPage }: { root: RefObject<HTMLElement | null>; html: string | null; onOpenPage?: (id: string) => void }) {
  const [nodes, setNodes] = useState<Element[]>([]);
  useEffect(() => {
    const box = root.current;
    if (!box) { setNodes([]); return; }
    const found = Array.from(box.querySelectorAll('div[data-kb-database]')).filter((n) => isUuid(n.getAttribute('data-kb-database')));
    found.forEach((n) => { n.textContent = ''; });
    setNodes(found.slice(0, MAX_DB_EMBEDS));
  }, [root, html]);
  return (
    <>
      {nodes.map((node, i) => createPortal(
        <div className="card" style={{ margin: '8px 0', padding: 10 }}>
          <KbDatabase pageId={node.getAttribute('data-kb-database')!} viewId={node.getAttribute('data-view') || undefined} embedded onOpenPage={onOpenPage} />
        </div>, node, `kb-db-${i}`))}
    </>
  );
}

type DbHit = { id: string; title: string; icon: string; views: { id: string; name: string; type: string }[] };

function DatabasePicker({ onInsert, onClose }: { onInsert: (html: string) => void; onClose: () => void }) {
  const [term, setTerm] = useState('');
  const [hits, setHits] = useState<DbHit[]>([]);
  const [db, setDb] = useState<DbHit | null>(null);
  const [view, setView] = useState('');
  useEffect(() => {
    let live = true;
    const timer = setTimeout(() => {
      rpc<DbHit[]>('docs', 'kb_db_list', { p_q: term }).then((r) => { if (live) setHits(r || []); }).catch(() => { if (live) setHits([]); });
    }, 200);
    return () => { live = false; clearTimeout(timer); };
  }, [term]);
  return (
    <Modal title="Show a database on this page" onClose={onClose}>
      <div className="stack">
        {!db ? (
          <>
            <label>Find a database<input autoFocus value={term} placeholder="Search database names" onChange={(e) => setTerm(e.target.value)} /></label>
            <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 4 }}>
              {hits.length === 0 && <li className="muted">No databases found. Make one with New page → Database.</li>}
              {hits.map((h) => <li key={h.id}><button type="button" className="small" onClick={() => { setDb(h); setView(h.views[0]?.id || ''); }}>{h.icon} {h.title}</button></li>)}
            </ul>
          </>
        ) : (
          <label>View to show
            <select value={view} onChange={(e) => setView(e.target.value)}>
              {db.views.map((v) => <option key={v.id} value={v.id}>{v.name} ({v.type})</option>)}
            </select>
          </label>
        )}
        <p className="muted" style={{ margin: 0, fontSize: 13 }}>Readers see live rows, and only if they may read the database.</p>
        <div className="form-actions">
          {db && <button type="button" className="primary" onClick={() => { onInsert(databaseHtml(db.id, view)); onClose(); }}>Insert</button>}
          {db && <button type="button" onClick={() => setDb(null)}>Back</button>}
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </div>
    </Modal>
  );
}

// Opens the picker on top of the page; onInsert gets the placeholder HTML. A plain function so the "/" menu can call it.
export function openDatabasePicker(onInsert: (html: string) => void): void {
  if (typeof document === 'undefined') return;
  const host = document.createElement('div');
  document.body.appendChild(host);
  const root = createRoot(host);
  const close = () => { root.unmount(); host.remove(); };
  root.render(<DatabasePicker onInsert={onInsert} onClose={close} />);
}
