import { ChangeEvent, ReactNode, useState } from 'react';
import { Field, QuickForm } from '@/components/FleetForms';
import { toast } from '@/components/Toast';
import { parseCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { NoMatch, RowSearch, kitTable, useRowSearch } from '@/components/KitTableSearch';
import { confirmDialog } from '@/components/ConfirmDialog';

// Small shared pieces for the sector "more tools" pages: a plain table, a button that opens a form, and a CSV import.

// `hidePhone: true` hides a low-value column on phones.
export type Col = [key: string, label: string, render?: (row: any) => ReactNode, hidePhone?: boolean];

export function Table({ rows, cols, empty, actions, search }: { rows: any[]; cols: Col[]; empty: string; actions?: (row: any) => ReactNode; search?: string }) {
  const { q, setQ, shown } = useRowSearch(rows, !!search);
  if (!rows?.length) return <p className="muted">{empty}</p>;
  const hide = (h?: boolean) => (h ? kitTable.hidePhone : undefined);
  return (
    <div className="table-wrap">
      {search && <RowSearch label={search} q={q} setQ={setQ} shown={shown.length} total={rows.length} />}
      {shown.length === 0 ? <NoMatch onClear={() => setQ('')} /> : (
      <table className={kitTable.table}>
        <thead><tr>{cols.map(([k, l, , h]) => <th key={k} scope="col" className={hide(h)}>{l}</th>)}{actions && <th scope="col"><span className="sr-only">Actions</span></th>}</tr></thead>
        <tbody>
          {shown.map((r, i) => (
            <tr key={r.id || r.value || i}>
              {cols.map(([k, , render, h]) => <td key={k} className={hide(h)}>{render ? render(r) : fmt(r[k])}</td>)}
              {actions && <td style={{ whiteSpace: 'nowrap' }}>{actions(r)}</td>}
            </tr>
          ))}
        </tbody>
      </table>
      )}
    </div>
  );
}

export const fmt = (v: any) => {
  if (v === null || v === undefined || v === '') return '';
  if (typeof v === 'boolean') return v ? 'Yes' : 'No';
  if (typeof v === 'number') return v.toLocaleString(undefined, { maximumFractionDigits: 2 });
  if (typeof v === 'string' && /^\d{4}-\d{2}-\d{2}T/.test(v)) return new Date(v).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });
  if (Array.isArray(v)) return v.join(', ');
  return String(v);
};

// A button that opens a form and sends it to one database function
export function FormButton({ label, title, fields, initial, run, okText, intro, primary, disabled, onDone }: {
  label: string; title: string; fields: Field[]; initial?: Record<string, any>; run: (v: Record<string, any>) => Promise<any>;
  okText: string; intro?: ReactNode; primary?: boolean; disabled?: boolean; onDone: (result: any) => void;
}) {
  const [open, setOpen] = useState(false);
  return (
    <>
      <button className={primary ? 'primary' : 'small'} disabled={disabled} onClick={() => setOpen(true)}>{label}</button>
      {open && <QuickForm title={title} fields={fields} initial={initial} okText={okText} intro={intro} submit={run}
        onClose={() => setOpen(false)} onSaved={(r) => { setOpen(false); onDone(r); }} />}
    </>
  );
}

// One click that calls the database after a plain-English confirmation
export function ConfirmButton({ label, confirm, run, okText, onDone, small = true }: { label: string; confirm?: string; run: () => Promise<any>; okText: string; onDone: (r: any) => void; small?: boolean }) {
  const { busy, run: go } = useSubmit();
  return (
    <button className={small ? 'small' : 'primary'} disabled={busy} onClick={async () => {
      if (confirm && !(await confirmDialog(confirm))) return;
      go(async () => {
        try { const r = await run(); toast.success(okText); onDone(r); } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
      });
    }}>{label}</button>
  );
}

// Reads a CSV file with a header row. Header names are matched loosely (case, spaces and dashes ignored),
// and "aliases" maps the names the function expects to the names spreadsheets tend to use.
export function CsvImport({ label, hint, aliases, send, onDone }: {
  label: string; hint: string; aliases: Record<string, string[]>; send: (rows: Record<string, string>[]) => Promise<any>; onDone: (r: any) => void;
}) {
  const { busy, run } = useSubmit();
  const [result, setResult] = useState<any>(null);
  const pick = async (e: ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    e.target.value = '';
    if (!file) return;
    const text = await file.text();
    run(async () => {
      try {
        const rows = toObjects(text, aliases);
        if (!rows.length) throw new Error('The file has no rows under the header');
        const r = await send(rows);
        setResult(r);
        toast.success('Imported');
        onDone(r);
      } catch (err: any) { toast.error('Could not import the file', { detail: err.message }); }
    });
  };
  return (
    <div className="card stack">
      <strong>{label}</strong>
      <p className="muted small">{hint}</p>
      <label className="small">Choose a CSV file <input type="file" accept=".csv,text/csv" disabled={busy} onChange={pick} /></label>
      {result && (
        <div className="small">
          {Object.entries(result).filter(([k]) => k !== 'problems' && k !== 'lines').map(([k, v]) => <span key={k} style={{ marginRight: 12 }}>{k.replace(/_/g, ' ')}: <b>{fmt(v as any)}</b></span>)}
          {Array.isArray(result.problems) && result.problems.length > 0 && (
            <ul>{result.problems.slice(0, 20).map((p: any, i: number) => <li key={i}>{p.reason}</li>)}</ul>
          )}
        </div>
      )}
    </div>
  );
}

const norm = (s: string) => s.toLowerCase().replace(/[^a-z0-9]/g, '');

export const toObjects = (text: string, aliases: Record<string, string[]>) => {
  const [head, ...body] = parseCsv(text);
  if (!head) return [];
  const index: Record<string, number> = {};
  const names = head.map(norm);
  Object.entries(aliases).forEach(([key, alts]) => {
    const i = names.findIndex((n) => [key, ...alts].map(norm).includes(n));
    if (i >= 0) index[key] = i;
  });
  return body.map((cells) => Object.fromEntries(Object.entries(index).map(([k, i]) => [k, (cells[i] || '').trim()])));
};

export const call = (schema: string, fn: string, params: Record<string, unknown> = {}) => rpc(schema, fn, params);
