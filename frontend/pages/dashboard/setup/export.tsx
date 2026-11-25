import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function CompanyExport() {
  return <AppShell><ExportApp /></AppShell>;
}

type Table = { key: string; label: string; module: string; rows: number };
type Past = { id: string; user_email: string | null; format: string; table_count: number; row_count: number; created_at: string };
const PAGE = 2000;

// Every row of one table for this company, a page at a time (the server only returns this company's rows)
async function fetchAll(key: string, onPage: (n: number) => void) {
  const out: any[] = [];
  for (let offset = 0; ; offset += PAGE) {
    const page: any[] = await rpc('accounting', 'export_rows', { p_key: key, p_offset: offset, p_limit: PAGE });
    out.push(...(page || []));
    onPage(out.length);
    if (!page || page.length < PAGE) return out;
  }
}

const cell = (v: any) => (v === null || v === undefined ? '' : typeof v === 'object' ? JSON.stringify(v) : v);
const toCsvRows = (rows: any[]) => {
  const cols: string[] = [];
  for (const r of rows) for (const k of Object.keys(r)) if (!cols.includes(k)) cols.push(k);
  return [cols, ...rows.map((r) => cols.map((c) => cell(r[c])))];
};
const stamp = () => new Date().toISOString().slice(0, 10);

function ExportApp() {
  const account = useAccount();
  const allowed = !!account?.isManager;
  const [data, setData] = useState<{ tables: Table[]; history: Past[] } | null>(null);
  const [error, setError] = useState('');
  const [picked, setPicked] = useState<Set<string>>(new Set());
  const [progress, setProgress] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc('accounting', 'export_catalog');
      setData(d);
      setPicked((current) => (current.size ? current : new Set(d.tables.filter((t: Table) => Number(t.rows) > 0).map((t: Table) => t.key))));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { if (allowed) load(); }, [allowed, load]);

  const chosen = useMemo(() => (data?.tables || []).filter((t) => picked.has(t.key)), [data, picked]);
  const totalRows = chosen.reduce((n, t) => n + Number(t.rows), 0);

  const toggle = (key: string) => setPicked((current) => {
    const next = new Set(current);
    if (next.has(key)) next.delete(key); else next.add(key);
    return next;
  });

  const download = (format: 'json' | 'csv') => run(async () => {
    if (!chosen.length) return;
    try {
      const all: Record<string, any[]> = {};
      let count = 0;
      for (let i = 0; i < chosen.length; i += 1) {
        const t = chosen[i];
        setProgress(`Reading ${t.label} (${i + 1} of ${chosen.length})`);
        const rows = await fetchAll(t.key, (n) => setProgress(`Reading ${t.label} (${i + 1} of ${chosen.length}), ${n} rows`));
        count += rows.length;
        if (format === 'csv') {
          if (rows.length) downloadCsv(`${t.key.replace('.', '-')}-${stamp()}.csv`, toCsvRows(rows));
          await new Promise((r) => setTimeout(r, 300)); // browsers drop downloads fired too close together
        } else {
          all[t.key] = rows;
        }
      }
      if (format === 'json') {
        const file = { exported_at: new Date().toISOString(), company_id: account?.tenantId, tables: all };
        const url = URL.createObjectURL(new Blob([JSON.stringify(file, null, 1)], { type: 'application/json' }));
        const link = document.createElement('a');
        link.href = url;
        link.download = `company-backup-${stamp()}.json`;
        document.body.appendChild(link);
        link.click();
        link.remove();
        setTimeout(() => URL.revokeObjectURL(url), 2000);
      }
      await rpc('accounting', 'log_export', { p_format: format, p_tables: chosen.map((t) => t.key), p_rows: count });
      toast.success('Your data is downloaded', { detail: `${count.toLocaleString()} rows from ${chosen.length} tables` });
      load();
    } catch (err: any) {
      toast.error('The download stopped', { detail: err.message });
    } finally {
      setProgress('');
    }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Download all your data</h1>
        <p className="muted">Take a full copy of your company’s records: customers, vendors, invoices, bills, the books, stock, people, CRM and shop orders. Only your company’s data is included. Keep it somewhere safe, it holds private information.</p>
      </div>
      <div className="actions"><Link href="/dashboard/setup" className="button ghost">Back to setup</Link></div>
    </div>
  );

  if (!account) return <div className="stack">{head}<SkeletonTable rows={6} columns={3} /></div>;
  if (!allowed) return <div className="stack">{head}<EmptyState icon="lock" title="Only an owner or admin can do this" line="Ask the owner of your company to download the data, or to make you an admin." /></div>;
  if (!data) return <div className="stack">{head}{error ? <ErrorNotice title="The list didn’t load" message={error} onRetry={load} /> : <div role="status" aria-label="Loading"><SkeletonTable rows={8} columns={3} /></div>}</div>;

  const modules = Array.from(new Set(data.tables.map((t) => t.module)));
  return (
    <div className="stack">
      {head}
      <section className="card stack">
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center', justifyContent: 'space-between' }}>
          <strong>{chosen.length} of {data.tables.length} tables picked, {totalRows.toLocaleString()} rows</strong>
          <span style={{ display: 'flex', gap: 8 }}>
            <button type="button" className="ghost small" onClick={() => setPicked(new Set(data.tables.map((t) => t.key)))}>Pick all</button>
            <button type="button" className="ghost small" onClick={() => setPicked(new Set())}>Clear</button>
          </span>
        </div>
        {modules.map((m) => (
          <fieldset key={m} style={{ border: 0, padding: 0, margin: 0 }}>
            <legend className="muted small" style={{ fontWeight: 600 }}>{m}</legend>
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(220px, 1fr))', gap: 6 }}>
              {data.tables.filter((t) => t.module === m).map((t) => (
                <label key={t.key} style={{ display: 'flex', gap: 8, alignItems: 'center', fontWeight: 400 }}>
                  <input type="checkbox" style={{ width: 'auto' }} checked={picked.has(t.key)} onChange={() => toggle(t.key)} disabled={busy} />
                  {t.label} <span className="muted small">({Number(t.rows).toLocaleString()})</span>
                </label>
              ))}
            </div>
          </fieldset>
        ))}
        {progress && <p role="status" aria-live="polite" className="muted small" style={{ margin: 0 }}>{progress}</p>}
        <div className="form-actions">
          <button type="button" className="primary" disabled={busy || !chosen.length} onClick={() => download('json')}>Download as one file (JSON)</button>
          <button type="button" disabled={busy || !chosen.length} onClick={() => download('csv')}>Download a spreadsheet per table (CSV)</button>
        </div>
        <p className="muted small" style={{ margin: 0 }}>The one-file copy keeps everything together and is best for a backup. The spreadsheets open in Excel or Google Sheets; your browser may ask once to allow several downloads.</p>
      </section>

      <section className="card">
        <h3 style={{ marginTop: 0 }}>Past downloads</h3>
        {data.history.length === 0 ? <p className="muted" style={{ margin: 0 }}>No one has downloaded your data yet.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>When</th><th>Who</th><th>Type</th><th>Tables</th><th>Rows</th></tr></thead>
              <tbody>
                {data.history.map((h) => (
                  <tr key={h.id}>
                    <td>{new Date(h.created_at).toLocaleString()}</td>
                    <td>{h.user_email || 'Unknown'}</td>
                    <td>{h.format === 'json' ? 'One file' : 'Spreadsheets'}</td>
                    <td>{h.table_count}</td>
                    <td>{Number(h.row_count).toLocaleString()}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
    </div>
  );
}
