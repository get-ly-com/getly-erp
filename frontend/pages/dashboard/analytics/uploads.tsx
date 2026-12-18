import { ChangeEvent, FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import AnalyticsNav, { PERIODS, periodDates } from '@/components/AnalyticsNav';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { money } from '@/lib/api';
import { downloadCsv, parseCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import a from '@/styles/analytics.module.css';

// Your own numbers beside ERP numbers: upload a sheet of targets, budgets or a stock count,
// match each row to a customer or item by name, and see the real figure and the difference.

type Upload = { id: string; name: string; match_to: 'customer' | 'item'; key_col: string; value_cols: string[]; rows: number; created_at: string; can_delete: boolean };
type Row = { label: string; uploaded: number | null; actual: number | null; difference: number | null; percent: number | null; matched: boolean };
type Compare = {
  upload: string; value_col: string; match_to: string; measure: string; measure_key: string; measures: { key: string; label: string }[];
  money: boolean; uses_dates: boolean; currency: string;
  result: { rows: Row[]; total: { uploaded: number | null; actual: number | null }; matched: number; unmatched: number };
};

const MAX_ROWS = 5000;
const MATCH = { customer: 'Customers (compared with invoices)', item: 'Items (compared with stock)' };

export default function UploadsPage() {
  return <AppShell><Uploads /></AppShell>;
}

function Uploads() {
  const [list, setList] = useState<{ can_add: boolean; uploads: Upload[] } | null>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [openId, setOpenId] = useState('');

  const load = () => rpc<{ can_add: boolean; uploads: Upload[] }>('analytics', 'list_uploads').then((data) => {
    setList(data);
    setError('');
    return data;
  }).catch((err) => { setError(err.message); return null; });
  useEffect(() => { load(); }, []);

  const open = list?.uploads.find((u) => u.id === openId) || list?.uploads[0] || null;

  const remove = async (u: Upload) => {
    if (!(await confirmDialog(`Delete the upload "${u.name}"? This can't be undone.`))) return;
    try {
      await rpc('analytics', 'delete_upload', { p_upload: u.id });
      toast.success('Upload deleted');
      setOpenId('');
      load();
    } catch (err: any) {
      toast.error('It wasnâ€™t deleted', { detail: err.message });
    }
  };

  return (
    <div className={`stack ${a.touch}`}>
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Your numbers</h1>
          <p className="muted">Upload targets, budgets or a stock count from a spreadsheet and see them beside your real figures. In Excel, use File, Save as, CSV.</p>
        </div>
        <div className="row-actions">
          {list?.can_add && <button className="primary" onClick={() => setAdding(true)}>Upload a sheet</button>}
        </div>
      </div>
      <ErrorNotice message={error} onRetry={load} />

      {list && list.uploads.length === 0 && (
        <div className="card">
          <EmptyState icon="analytics" title="No uploads yet"
            line="For example, a sheet with each customerâ€™s sales target for the year, or a stock count with each itemâ€™s counted quantity."
            action={list.can_add ? { label: 'Upload a sheet', onClick: () => setAdding(true) } : undefined} />
        </div>
      )}

      {list && list.uploads.length > 0 && open && (
        <>
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Upload</th><th>Matched to</th><th className="num">Rows</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {list.uploads.map((u) => (
                  <tr key={u.id} className={u.id === open.id ? 'active' : ''}>
                    <td><button className="link" onClick={() => setOpenId(u.id)} aria-current={u.id === open.id || undefined}>{u.name}</button></td>
                    <td>{u.match_to === 'customer' ? 'Customers' : 'Items'}</td>
                    <td className="num">{u.rows.toLocaleString()}</td>
                    <td><div className="row-actions">{u.can_delete && <button className="small ghost danger" onClick={() => remove(u)} aria-label={`Delete ${u.name}`}>Delete</button>}</div></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <CompareView key={open.id} upload={open} />
        </>
      )}

      {adding && <AddUpload onClose={() => setAdding(false)} onSaved={(id) => { setAdding(false); setOpenId(id); load(); }} />}
    </div>
  );
}

function CompareView({ upload }: { upload: Upload }) {
  const [col, setCol] = useState(upload.value_cols[0]);
  const [measure, setMeasure] = useState('');
  const [period, setPeriod] = useState('year');
  const [data, setData] = useState<Compare | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  const run = async () => {
    const [from, to] = periodDates(period);
    setBusy(true);
    try {
      setData(await rpc<Compare>('analytics', 'upload_compare', { p_upload: upload.id, p_value_col: col, p_measure: measure || null, p_from: from, p_to: to }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setBusy(false);
    }
  };
  useEffect(() => { run(); }, [col, measure, period]);

  const fmt = (v: number | null, isMoney = data?.money) => (v === null || v === undefined ? 'â€”' : isMoney ? money(v, data?.currency) : Number(v).toLocaleString(undefined, { maximumFractionDigits: 2 }));
  const totalPct = data?.result.total.uploaded ? Math.round((100 * Number(data.result.total.actual || 0)) / Number(data.result.total.uploaded)) : null;

  const download = () => {
    if (!data) return;
    downloadCsv(`${upload.name.replace(/[^\w -]+/g, '').trim().replace(/\s+/g, '-').toLowerCase() || 'upload'}-compared.csv`, [
      [upload.key_col, col, data.measure, 'Difference', '% of uploaded', 'Matched'],
      ...data.result.rows.map((r) => [r.label, r.uploaded ?? '', r.actual ?? '', r.difference ?? '', r.percent ?? '', r.matched ? 'Yes' : 'No'])
    ]);
  };

  return (
    <div className="stack" aria-busy={busy || undefined}>
      <div className="card">
        <div className="form-grid">
          {upload.value_cols.length > 1 && (
            <label>Your column
              <select value={col} onChange={(e) => setCol(e.target.value)}>
                {upload.value_cols.map((c) => <option key={c} value={c}>{c}</option>)}
              </select>
            </label>
          )}
          <label>Compare with
            <select value={measure || data?.measure_key || ''} onChange={(e) => setMeasure(e.target.value)}>
              {(data?.measures || []).map((m) => <option key={m.key} value={m.key}>{m.label}</option>)}
            </select>
          </label>
          {(data?.uses_dates ?? upload.match_to === 'customer') && (
            <label>Period
              <select value={period} onChange={(e) => setPeriod(e.target.value)}>
                {PERIODS.filter((p) => p.id !== 'custom').map(({ id, name }) => <option key={id} value={id}>{name}</option>)}
              </select>
            </label>
          )}
        </div>
      </div>

      <ErrorNotice message={error} onRetry={run} />

      {data && (
        <>
          <p className={a.headline}>
            <span>{col} against {data.measure.toLowerCase()}</span>
            <strong>{fmt(data.result.total.actual)} of {fmt(data.result.total.uploaded, false)}</strong>
            <span>{totalPct !== null ? `${totalPct}% Â· ` : ''}{data.result.matched} matched{data.result.unmatched ? `, ${data.result.unmatched} not found` : ''}</span>
          </p>
          {data.result.unmatched > 0 && (
            <p className="notice" role="status">
              {data.result.unmatched} {data.result.unmatched === 1 ? 'name wasnâ€™t' : 'names werenâ€™t'} found among your {upload.match_to === 'customer' ? 'customers' : 'items'}. Theyâ€™re listed at the bottom; check the spelling in your sheet.
            </p>
          )}
          <div className="card table-wrap">
            <div className="row-actions" style={{ justifyContent: 'flex-end' }}><button className="small" onClick={download}>Download CSV</button></div>
            <table>
              <thead>
                <tr><th>{upload.key_col}</th><th className="num">{col}</th><th className="num">{data.measure}</th><th className="num">Difference</th><th className="num">% of yours</th></tr>
              </thead>
              <tbody>
                {data.result.rows.length === 0 && <tr><td colSpan={5} style={{ padding: 0 }}><EmptyState compact icon="search" title="No rows with numbers in this column" /></td></tr>}
                {data.result.rows.map((r) => (
                  <tr key={r.label} className={r.matched ? '' : 'muted'}>
                    <td className="wrap">{r.label}{!r.matched && <span className="small"> Â· not found</span>}</td>
                    <td className="num">{fmt(r.uploaded, false)}</td>
                    <td className="num">{r.matched ? fmt(r.actual) : 'â€”'}</td>
                    <td className={`num ${r.difference !== null && r.difference < 0 ? 'negative' : ''}`}>{r.difference === null ? 'â€”' : `${r.difference > 0 ? '+' : ''}${fmt(r.difference)}`}</td>
                    <td className="num">{r.percent === null ? 'â€”' : `${r.percent}%`}</td>
                  </tr>
                ))}
              </tbody>
            </table>
            <p className="muted small">Names are matched ignoring capitals and extra spaces. Totals count matched rows only.</p>
          </div>
        </>
      )}
    </div>
  );
}

function AddUpload({ onClose, onSaved }: { onClose: () => void; onSaved: (id: string) => void }) {
  const [name, setName] = useState('');
  const [matchTo, setMatchTo] = useState<'customer' | 'item'>('customer');
  const [table, setTable] = useState<string[][]>([]);
  const [fileName, setFileName] = useState('');
  const [keyCol, setKeyCol] = useState(0);
  const [valueCols, setValueCols] = useState<number[]>([]);
  const [error, setError] = useState('');
  const [saving, setSaving] = useState(false);

  const head = table[0] || [];
  const body = useMemo(() => table.slice(1), [table]);
  const numeric = (i: number) => body.slice(0, 50).some((r) => cleanNumber(r[i]) !== null);

  const readFile = async (e: ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    setError('');
    if (!file) return;
    if (file.size > 5 * 1024 * 1024) { setError('Choose a file under 5 MB.'); return; }
    if (!/\.csv$/i.test(file.name)) { setError('Choose a .csv file. In Excel, use File, Save as, CSV.'); return; }
    const rows = parseCsv(await file.text());
    if (rows.length < 2) { setError('The file needs a header row and at least one row of numbers.'); return; }
    if (rows.length - 1 > MAX_ROWS) { setError(`The file has ${(rows.length - 1).toLocaleString()} rows. Upload up to ${MAX_ROWS.toLocaleString()}.`); return; }
    setTable(rows);
    setFileName(file.name);
    if (!name) setName(file.name.replace(/\.csv$/i, '').slice(0, 80));
    const nums = rows[0].map((_, i) => i).filter((i) => rows.slice(1, 51).some((r) => cleanNumber(r[i]) !== null));
    const firstText = rows[0].findIndex((_, i) => !nums.includes(i));
    setKeyCol(firstText >= 0 ? firstText : 0);
    setValueCols(nums.filter((i) => i !== (firstText >= 0 ? firstText : 0)).slice(0, 10));
  };

  const toggle = (i: number) => setValueCols((cur) => (cur.includes(i) ? cur.filter((x) => x !== i) : cur.length >= 10 ? cur : [...cur, i]));

  const save = async (e: FormEvent) => {
    e.preventDefault();
    if (!table.length) { setError('Choose a file first.'); return; }
    if (!valueCols.length) { setError('Tick at least one column of numbers.'); return; }
    const names = valueCols.map((i) => (head[i] || `Column ${i + 1}`).trim().slice(0, 80));
    if (new Set(names).size !== names.length) { setError('Two of the ticked columns have the same heading. Rename one in your sheet.'); return; }
    setSaving(true);
    try {
      const rows = body.map((r) => ({
        key: (r[keyCol] || '').trim(),
        vals: Object.fromEntries(valueCols.map((i, n) => [names[n], cleanNumber(r[i])]).filter(([, v]) => v !== null))
      })).filter((r) => r.key);
      const res = await rpc<{ id: string; rows: number }>('analytics', 'save_upload', {
        p_name: name.trim(), p_match_to: matchTo, p_key_col: (head[keyCol] || 'Name').trim().slice(0, 80), p_value_cols: names, p_rows: rows
      });
      toast.success('Sheet uploaded', { detail: `${res.rows.toLocaleString()} rows saved.` });
      onSaved(res.id);
    } catch (err: any) {
      setError(err.message);
    } finally {
      setSaving(false);
    }
  };

  return (
    <Modal title="Upload a sheet" onClose={onClose} wide>
      <form className="stack" onSubmit={save}>
        <label>CSV file<input type="file" accept=".csv,text/csv" onChange={readFile} /></label>
        {fileName && <p className="muted small">{fileName}: {body.length.toLocaleString()} rows, {head.length} columns.</p>}
        <label>Name<input value={name} maxLength={80} onChange={(e) => setName(e.target.value)} placeholder="Sales targets 2027" required /></label>
        <label>Each row is a
          <select value={matchTo} onChange={(e) => setMatchTo(e.target.value as 'customer' | 'item')}>
            {Object.entries(MATCH).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        {head.length > 0 && (
          <>
            <label>Column with the {matchTo === 'customer' ? 'customer' : 'item'} name
              <select value={keyCol} onChange={(e) => { const i = Number(e.target.value); setKeyCol(i); setValueCols((c) => c.filter((x) => x !== i)); }}>
                {head.map((h, i) => <option key={i} value={i}>{h || `Column ${i + 1}`}</option>)}
              </select>
            </label>
            <fieldset>
              <legend>Columns of numbers to compare (up to 10)</legend>
              {head.map((h, i) => i !== keyCol && (
                <label key={i} className="check">
                  <input type="checkbox" checked={valueCols.includes(i)} onChange={() => toggle(i)} disabled={!numeric(i)} />
                  {h || `Column ${i + 1}`}{!numeric(i) && <span className="muted small"> (no numbers)</span>}
                </label>
              ))}
            </fieldset>
            <div className="table-wrap">
              <table>
                <thead><tr>{head.map((h, i) => <th key={i}>{h}</th>)}</tr></thead>
                <tbody>{body.slice(0, 5).map((r, n) => <tr key={n}>{head.map((_, i) => <td key={i}>{r[i]}</td>)}</tr>)}</tbody>
              </table>
            </div>
          </>
        )}
        <ErrorNotice message={error} />
        <div className="row-actions">
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
          <button className="primary" type="submit" disabled={saving || !table.length}>{saving ? 'Uploadingâ€¦' : 'Upload'}</button>
        </div>
      </form>
    </Modal>
  );
}

// "1,200", "$1,200.50", "(300)" and "12%" become numbers; anything else is skipped
function cleanNumber(raw: string | undefined): number | null {
  if (raw === undefined) return null;
  let s = raw.trim();
  if (!s) return null;
  const negative = /^\(.*\)$/.test(s) || s.startsWith('-');
  s = s.replace(/[()\s,$Â£â‚¬%-]/g, '').replace(/^[A-Z]{3}/i, '');
  if (!/^\d{1,15}(\.\d{1,6})?$/.test(s)) return null;
  return negative ? -Number(s) : Number(s);
}
