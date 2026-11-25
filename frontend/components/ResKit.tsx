import { FormEvent, ReactNode, useEffect, useState } from 'react';
import { tabKeyDown, tabProps } from '@/components/tabKeys';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import x from '@/styles/industryScreens.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { NoMatch, RowSearch, kitTable, useRowSearch } from '@/components/KitTableSearch';
import { confirmDialog } from '@/components/ConfirmDialog';

// Small building blocks shared by the energy, oil and gas, mining and resource report pages.

export const num = (v: any) => Number(v || 0);
export const qty = (v: any, digits = 3) => (v === null || v === undefined || v === '' ? '—' : num(v).toLocaleString(undefined, { maximumFractionDigits: digits }));
export const date = (v: any) => (v ? formatDate(String(v).slice(0, 10)) : '—');
export const cash = (v: any) => (v === null || v === undefined ? '—' : money(v));
export const pct = (v: any) => (v === null || v === undefined ? '—' : `${qty(v, 2)}%`);

export function useOverview(schema: string, fn: string, params: Record<string, unknown> = {}) {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const key = JSON.stringify(params);
  // On failure `data` still falls back to {} so older pages keep rendering; newer pages show `error` with a retry.
  const reload = () => rpc(schema, fn, params).then((d) => { setError(''); setData(d); }).catch((err) => { setError(err.message || 'Could not load'); toast.error(err.message); setData((d: any) => d || {}); });
  useEffect(() => { reload(); }, [key]); // eslint-disable-line react-hooks/exhaustive-deps
  return { data, error, reload };
}

// Runs one action, shows the result or the error in plain words, then reloads.
export function useAct(reload?: () => Promise<any>) {
  const { busy, run } = useSubmit();
  const act = (task: () => Promise<any>, done?: string | ((r: any) => string), confirm?: string) => run(async () => {
    if (confirm && !(await confirmDialog(confirm))) return;
    try {
      const r = await task();
      if (done) toast.success(typeof done === 'function' ? done(r) : done);
      if (reload) await reload();
      return r;
    } catch (err: any) { toast.error(err.message); }
  });
  return { busy, act };
}

export function Tabs<T extends string>({ tabs, tab, setTab, label, panelId }: { tabs: [T, string][]; tab: T; setTab: (t: any) => void; label: string; panelId?: string }) {
  return (
    <div className="tabs" role="tablist" aria-label={label} onKeyDown={tabKeyDown(tabs.map(([k]) => k), tab, setTab)}>
      {tabs.map(([k, l]) => <button key={k} {...tabProps(k, tab === k, panelId)} className={tab === k ? 'active' : ''} onClick={() => setTab(k)}>{l}</button>)}
    </div>
  );
}

// [label, cell, align, hide]. `hide` is `true` or `{ hideSm: true }`: drops a low-value column on phones (under 640px).
export type Col = [string, (row: any) => ReactNode, ('right' | 'left')?, (boolean | { hideSm?: boolean })?];

export function Table({ title, rows, cols, empty, actions, toolbar, children, search }: { title?: string; rows: any[] | undefined; cols: Col[]; empty?: string; actions?: ReactNode; toolbar?: ReactNode; children?: ReactNode; search?: string }) {
  const { q, setQ, shown } = useRowSearch(rows, !!search);
  const hidden = (h?: Col[3]) => h === true || (typeof h === 'object' && !!h?.hideSm);
  const cls = (a?: string, h?: Col[3]) => [a === 'right' ? 'num' : '', hidden(h) ? kitTable.hidePhone : ''].filter(Boolean).join(' ') || undefined;
  return (
    <div className="card table-wrap">
      {(title || actions) && (
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
          {title ? <h3 style={{ margin: 0 }}>{title}</h3> : <span />}
          {actions && <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>{actions}</div>}
        </div>
      )}
      {toolbar && <div className={x.toolbar}>{toolbar}</div>}
      {children}
      {search && rows && rows.length > 0 && <RowSearch label={search} q={q} setQ={setQ} shown={shown!.length} total={rows.length} />}
      {!rows ? <div role="status" aria-label={`Loading ${title || 'rows'}`}><SkeletonTable rows={3} columns={cols.length} /></div>
        : rows.length === 0 ? <EmptyState compact title={empty || 'Nothing here yet.'} />
        : shown!.length === 0 ? <NoMatch onClear={() => setQ('')} />
        : (
          <table className={kitTable.table}>
            <thead><tr>{cols.map(([l, , a, h], i) => <th key={i} scope="col" className={cls(a, h)} style={a === 'right' ? { textAlign: 'right' } : undefined}>{l}</th>)}</tr></thead>
            <tbody>{shown!.map((r, i) => (
              <tr key={r.id || i}>{cols.map(([, f, a, h], j) => <td key={j} className={cls(a, h)} style={a === 'right' ? { textAlign: 'right' } : undefined}>{f(r)}</td>)}</tr>
            ))}</tbody>
          </table>
        )}
    </div>
  );
}

export type Field = {
  key: string; label: string;
  type?: 'text' | 'number' | 'date' | 'datetime-local' | 'month' | 'select' | 'checkbox' | 'textarea';
  options?: [string, string][]; required?: boolean; help?: string; step?: string;
};

// A button that opens a form; onSubmit gets the values and may throw a plain-English error.
export function FormButton({ label, title, fields, initial = {}, onSubmit, primary, small, disabled }: {
  label: string; title?: string; fields: Field[]; initial?: Record<string, any>;
  onSubmit: (form: Record<string, any>) => Promise<any>; primary?: boolean; small?: boolean; disabled?: boolean;
}) {
  const [open, setOpen] = useState(false);
  return (
    <>
      <button type="button" className={primary ? 'primary' : small ? 'link' : undefined} disabled={disabled} onClick={() => setOpen(true)}>{label}</button>
      {open && <FormModal title={title || label} fields={fields} initial={initial} onClose={() => setOpen(false)} onSubmit={onSubmit} />}
    </>
  );
}

export function FormModal({ title, fields, initial, onClose, onSubmit }: { title: string; fields: Field[]; initial: Record<string, any>; onClose: () => void; onSubmit: (f: Record<string, any>) => Promise<any> }) {
  const [form, setForm] = useState<Record<string, any>>(() => {
    const f: Record<string, any> = {};
    fields.forEach((x) => { f[x.key] = initial[x.key] ?? (x.type === 'checkbox' ? false : x.type === 'select' && x.options?.length ? x.options[0][0] : ''); });
    return f;
  });
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => { try { await onSubmit(form); onClose(); } catch (err: any) { toast.error(err.message); } });
  };
  return (
    <Modal title={title} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        {fields.map((f) => (
          <label key={f.key} style={f.type === 'checkbox' ? { display: 'flex', gap: 8, alignItems: 'center' } : undefined}>
            {f.type === 'checkbox'
              ? <><input type="checkbox" checked={!!form[f.key]} onChange={(e) => setForm({ ...form, [f.key]: e.target.checked })} />{f.label}</>
              : <>{f.label}
                {f.type === 'select'
                  ? <select value={form[f.key]} required={f.required} onChange={(e) => setForm({ ...form, [f.key]: e.target.value })}>
                      {!f.required && <option value="">—</option>}
                      {(f.options || []).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
                    </select>
                  : f.type === 'textarea'
                    ? <textarea value={form[f.key]} required={f.required} onChange={(e) => setForm({ ...form, [f.key]: e.target.value })} />
                    : <input type={f.type || 'text'} step={f.type === 'number' ? (f.step || 'any') : undefined} value={form[f.key]} required={f.required}
                        onChange={(e) => setForm({ ...form, [f.key]: e.target.value })} />}
              </>}
            {f.help && <small className="muted">{f.help}</small>}
          </label>
        ))}
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

// Minimal CSV reader: first row is the header, quoted fields and commas inside quotes are handled.
export function parseCsv(text: string): Record<string, string>[] {
  const rows: string[][] = [];
  let row: string[] = []; let cell = ''; let quoted = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (quoted) {
      if (c === '"' && text[i + 1] === '"') { cell += '"'; i++; } else if (c === '"') quoted = false; else cell += c;
    } else if (c === '"') quoted = true;
    else if (c === ',' || c === ';' || c === '\t') { row.push(cell); cell = ''; }
    else if (c === '\n' || c === '\r') { if (c === '\r' && text[i + 1] === '\n') i++; row.push(cell); rows.push(row); row = []; cell = ''; }
    else cell += c;
  }
  if (cell !== '' || row.length) { row.push(cell); rows.push(row); }
  const clean = rows.filter((r) => r.some((x) => x.trim() !== ''));
  if (clean.length < 2) return [];
  const head = clean[0].map((h) => h.trim().toLowerCase().replace(/[^a-z0-9]+/g, '_').replace(/^_|_$/g, ''));
  return clean.slice(1).map((r) => Object.fromEntries(head.map((h, i) => [h, (r[i] ?? '').trim()])));
}

export function CsvImport({ label, columns, onRows }: { label: string; columns: string; onRows: (rows: Record<string, string>[]) => Promise<any> }) {
  const [result, setResult] = useState<any>(null);
  const { busy, run } = useSubmit();
  const pick = (e: any) => {
    const file: File | undefined = e.target.files?.[0];
    e.target.value = '';
    if (!file) return;
    run(async () => {
      try {
        const rows = parseCsv(await file.text());
        if (!rows.length) throw new Error('The file has no rows under its header line');
        const r = await onRows(rows);
        setResult(r);
        toast.success(`${r?.added ?? 0} added${r?.duplicates ? `, ${r.duplicates} already there` : ''}${r?.failed ? `, ${r.failed} could not be read` : ''}`);
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <div>
      <label className="button" style={{ cursor: 'pointer' }}>
        {busy ? 'Importing…' : label}
        <input type="file" accept=".csv,text/csv,.txt" style={{ display: 'none' }} disabled={busy} onChange={pick} />
      </label>
      <small className="muted" style={{ display: 'block' }}>Columns: {columns}</small>
      {result?.errors?.length > 0 && (
        <ul className="muted" style={{ fontSize: 13 }}>{result.errors.slice(0, 10).map((e: any) => <li key={e.row}>Row {e.row}: {e.error}</li>)}</ul>
      )}
    </div>
  );
}

// Downloads a list of objects as a CSV file
export function downloadCsv(name: string, rows: any[]) {
  if (!rows?.length) { toast.error('Nothing to download'); return; }
  const keys = Array.from(new Set(rows.flatMap((r) => Object.keys(r))));
  const esc = (v: any) => { const s = v === null || v === undefined ? '' : typeof v === 'object' ? JSON.stringify(v) : String(v); return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s; };
  const csv = [keys.join(','), ...rows.map((r) => keys.map((k) => esc(r[k])).join(','))].join('\n');
  const a = document.createElement('a');
  a.href = URL.createObjectURL(new Blob([csv], { type: 'text/csv' }));
  a.download = `${name}.csv`;
  a.click();
  URL.revokeObjectURL(a.href);
}

const label = (k: string) => k.replace(/_/g, ' ').replace(/^./, (c) => c.toUpperCase());

// Shows any figures object: plain values as a list, lists of rows as tables (each with a CSV download).
export function Figures({ data, name }: { data: any; name: string }) {
  if (!data) return null;
  const plain = Object.entries(data).filter(([, v]) => v === null || typeof v !== 'object');
  const objects = Object.entries(data).filter(([, v]) => v && typeof v === 'object' && !Array.isArray(v));
  const lists = Object.entries(data).filter(([, v]) => Array.isArray(v)) as [string, any[]][];
  return (
    <div className="stack">
      {plain.length > 0 && (
        <div className="card"><dl style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(180px, 1fr))', gap: 12, margin: 0 }}>
          {plain.map(([k, v]) => <div key={k}><dt className="muted">{label(k)}</dt><dd style={{ margin: 0, fontWeight: 600 }}>{typeof v === 'number' ? qty(v, 4) : typeof v === 'boolean' ? (v ? 'Yes' : 'No') : String(v ?? '—')}</dd></div>)}
        </dl></div>
      )}
      {objects.map(([k, v]) => <div key={k}><h4 style={{ margin: '4px 0' }}>{label(k)}</h4><Figures data={v} name={`${name}-${k}`} /></div>)}
      {lists.map(([k, rows]) => {
        const keys = Array.from(new Set(rows.flatMap((r) => (r && typeof r === 'object' ? Object.keys(r) : ['value']))));
        return (
          <Table key={k} title={label(k)} rows={rows.map((r) => (r && typeof r === 'object' ? r : { value: r }))}
            cols={keys.map((c) => [label(c), (r: any) => (typeof r[c] === 'number' ? qty(r[c], 4) : typeof r[c] === 'boolean' ? (r[c] ? 'Yes' : 'No') : String(r[c] ?? '—')), typeof rows[0]?.[c] === 'number' ? 'right' : 'left'] as Col)}
            actions={<button type="button" onClick={() => downloadCsv(`${name}-${k}`, rows)}>Download CSV</button>} />
        );
      })}
    </div>
  );
}

export const opts = (list: any[] | undefined, labelKey = 'name'): [string, string][] => (list || []).map((x) => [x.id, x[labelKey]]);
