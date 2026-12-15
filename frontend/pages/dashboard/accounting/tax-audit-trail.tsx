import { Fragment, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';

type Row = { id: number; at: string; area: string; action: 'added' | 'changed' | 'deleted'; record_id: string | null; changed: string[] | null;
  before: Record<string, unknown> | null; after: Record<string, unknown> | null; who: string; still_member: boolean };
type Point = { kind: string; at: string; record_id: string | null; why: string };
type Trail = { from: string; to: string; areas: string[]; rows: Row[]; points: Point[] };

const daysAgo = (n: number) => {
  const d = new Date();
  d.setDate(d.getDate() - n);
  return d.toISOString().slice(0, 10);
};
const show = (v: unknown) => (v === null || v === undefined || v === '' ? '(empty)' : typeof v === 'object' ? JSON.stringify(v) : String(v));
const HIDDEN = new Set(['id', 'tenant_id', 'created_at', 'updated_at', 'created_by']);

export default function TaxAuditTrail() {
  return <AppShell><AuditTrail /></AppShell>;
}

function AuditTrail() {
  const [from, setFrom] = useState(daysAgo(90));
  const [to, setTo] = useState(today());
  const [area, setArea] = useState('');
  const [data, setData] = useState<Trail | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<number | null>(null);

  const load = useCallback(async () => {
    try {
      setData(await rpc<Trail>('accounting', 'tax_audit_trail', { p_from: from, p_to: to, p_area: area || null }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [from, to, area]);
  useEffect(() => { load(); }, [load]);

  const download = () => {
    if (!data) return;
    const cell = (s: string) => `"${s.replace(/"/g, '""')}"`;
    const lines = [['When', 'Who', 'Area', 'Action', 'Record', 'Fields changed', 'Before', 'After'].join(',')].concat(data.rows.map((r) => [
      r.at, r.who, r.area, r.action, r.record_id ?? '', (r.changed ?? []).join(' '), JSON.stringify(r.before ?? {}), JSON.stringify(r.after ?? {})
    ].map((v) => cell(String(v))).join(',')));
    const url = URL.createObjectURL(new Blob([lines.join('\n')], { type: 'text/csv' }));
    const a = document.createElement('a');
    a.href = url;
    a.download = `tax-audit-trail-${from}-to-${to}.csv`;
    a.click();
    URL.revokeObjectURL(url);
  };

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Tax audit trail" line="Every change to tax rates, tax office links, transfer pricing and customs is written down by itself: who, when, and what it was before. Nobody can edit this log.">
        {data && data.rows.length > 0 && <button onClick={download}>Download for the inspector</button>}
      </PageHead>
      <div className="card form-grid">
        <label>From<input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
        <label>To<input type="date" value={to} onChange={(e) => setTo(e.target.value)} /></label>
        <label>Area
          <select value={area} onChange={(e) => setArea(e.target.value)}>
            <option value="">Everything</option>
            {(data?.areas ?? []).map((a) => <option key={a} value={a}>{a}</option>)}
          </select>
        </label>
      </div>
      <ErrorNotice message={error} onRetry={load} />
      {!data && !error && <SkeletonTable />}

      {data && data.points.length > 0 && (
        <div className="card">
          <h2>Worth checking before an inspection</h2>
          <ul>{data.points.map((p, i) => <li key={i}>{formatDate(p.at)}: {p.why}</li>)}</ul>
        </div>
      )}

      {data && data.rows.length === 0 && (
        <EmptyState tone="done" icon="shield" title="No tax changes in these dates" line="Changes to tax set-up will appear here as they happen." />
      )}

      {data && data.rows.length > 0 && (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>When</th><th>Who</th><th>Area</th><th>What happened</th><th /></tr></thead>
            <tbody>
              {data.rows.map((r) => (
                <Fragment key={r.id}>
                  <tr>
                    <td>{formatDate(r.at)} <span className="muted">{new Date(r.at).toLocaleTimeString()}</span></td>
                    <td>{r.who}{!r.still_member && <div className="muted">No longer in the company</div>}</td>
                    <td>{r.area}</td>
                    <td className="wrap">{r.action === 'changed' ? `Changed ${(r.changed ?? []).filter((k) => !HIDDEN.has(k)).join(', ')}` : r.action === 'added' ? 'Added' : 'Deleted'}</td>
                    <td><button type="button" className="small ghost" aria-expanded={open === r.id} onClick={() => setOpen(open === r.id ? null : r.id)}>
                      {open === r.id ? 'Hide' : 'Details'}</button></td>
                  </tr>
                  {open === r.id && (
                    <tr><td colSpan={5}><Details row={r} /></td></tr>
                  )}
                </Fragment>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}

function Details({ row }: { row: Row }) {
  const keys = Array.from(new Set([...Object.keys(row.before ?? {}), ...Object.keys(row.after ?? {})])).filter((k) => !HIDDEN.has(k));
  const changed = new Set(row.changed ?? []);
  return (
    <table>
      <thead><tr><th>Field</th><th>Before</th><th>After</th></tr></thead>
      <tbody>
        {keys.map((k) => (
          <tr key={k}>
            <td>{changed.has(k) ? <strong>{k.replace(/_/g, ' ')}</strong> : k.replace(/_/g, ' ')}</td>
            <td className="wrap">{row.before ? show(row.before[k]) : '-'}</td>
            <td className="wrap">{row.after ? show(row.after[k]) : '-'}</td>
          </tr>
        ))}
      </tbody>
    </table>
  );
}
