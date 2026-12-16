import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import SecurityNav from '@/components/SecurityNav';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { FilterPills, PageHead } from '@/components/AccountingKit';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';

// Permission audit: every change to who can do what, with a risk level and the reason (migration 8430)
export default function PermissionAudit() {
  return <AppShell><AuditApp /></AppShell>;
}

type Risk = 'high' | 'medium' | 'low';
type Change = {
  id: number; kind: string; key: string | null; actor: string | null; target: string | null;
  detail: Record<string, unknown>; at: string; risk: Risk; why: string;
};
type Audit = { days: number; events: Change[]; high: number; medium: number; kinds: string[] };
type RiskFilter = 'all' | Risk;

const PERIODS = [7, 30, 90, 365];
const KIND_LABEL: Record<string, string> = {
  role_saved: 'Role saved', role_deleted: 'Role deleted', role_assigned: 'Role given', role_removed: 'Role taken away',
  override: 'Exception set', policy_saved: 'Security policy changed', frozen: 'Access frozen', sod_saved: 'Duty-split rule changed',
  requested: 'Access asked for', request_approved: 'Request approved', request_rejected: 'Request turned down',
  delegated: 'Cover given', delegation_revoked: 'Cover ended', break_glass: 'Emergency access opened', break_glass_closed: 'Emergency access closed'
};
const label = (k: string) => KIND_LABEL[k] || k.replace(/_/g, ' ');
const when = (v: string) => new Date(v).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });
const what = (c: Change) => {
  const d = c.detail || {};
  const parts = [c.key, d.role as string, d.effect as string, d.reason as string].filter(Boolean);
  return parts.join(' · ');
};

function AuditApp() {
  const [days, setDays] = useState(90);
  const [kind, setKind] = useState('');
  const [risk, setRisk] = useState<RiskFilter>('all');
  const [search, setSearch] = useState('');
  const [data, setData] = useState<Audit | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(() => {
    setError('');
    rpc<Audit>('public', 'access_audit', { p_days: days, p_kind: kind || null })
      .then(setData)
      .catch((e) => setError(e.message || 'The audit did not load.'));
  }, [days, kind]);
  useEffect(load, [load]);

  const head = (
    <>
      <PageHead title="Permission audit" line="Every change to who can do what, newest first. Each change gets a risk level and a plain reason. This log cannot be edited." />
      <SecurityNav />
    </>
  );

  if (error && !data) return <div className="stack">{head}<ErrorNotice title="The audit didn't load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" role="status" aria-label="Loading audit">{head}<SkeletonStats count={3} /><Skeleton height={200} /></div>;

  const term = search.trim().toLowerCase();
  const shown = data.events
    .filter((c) => risk === 'all' || c.risk === risk)
    .filter((c) => !term || `${c.actor} ${c.target} ${c.key} ${label(c.kind)} ${JSON.stringify(c.detail)}`.toLowerCase().includes(term));

  const exportCsv = () => downloadCsv(`permission-audit-${new Date().toISOString().slice(0, 10)}.csv`, [
    ['When', 'Change', 'Made by', 'For', 'Details', 'Risk', 'Why'],
    ...shown.map((c) => [c.at, label(c.kind), c.actor, c.target, what(c), c.risk, c.why])
  ]);

  return (
    <div className="stack">
      {head}
      <div className="stats">
        <div className="card"><div className="stat-label">Changes in {data.days} days</div><div className="stat-value">{data.events.length.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">High risk</div><div className="stat-value">{data.high.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Worth a look</div><div className="stat-value">{data.medium.toLocaleString()}</div></div>
      </div>

      <section className="card stack">
        <div style={{ display: 'flex', flexWrap: 'wrap', gap: 12, alignItems: 'end' }}>
          <label>Period
            <select value={days} onChange={(e) => setDays(Number(e.target.value))}>
              {PERIODS.map((p) => <option key={p} value={p}>Last {p} days</option>)}
            </select>
          </label>
          <label>Kind of change
            <select value={kind} onChange={(e) => setKind(e.target.value)}>
              <option value="">All changes</option>
              {data.kinds.map((k) => <option key={k} value={k}>{label(k)}</option>)}
            </select>
          </label>
          <label>Search
            <input type="search" placeholder="Person, permission or role" value={search} onChange={(e) => setSearch(e.target.value)} />
          </label>
          <button type="button" className="btn ghost" onClick={exportCsv} disabled={shown.length === 0}>Download CSV</button>
        </div>
        <FilterPills<RiskFilter>
          label="Filter by risk"
          value={risk}
          onChange={setRisk}
          options={[
            { id: 'all', label: 'All', count: data.events.length },
            { id: 'high', label: 'High', count: data.high },
            { id: 'medium', label: 'Medium', count: data.medium },
            { id: 'low', label: 'Low', count: data.events.length - data.high - data.medium }
          ]}
        />
        {shown.length === 0 ? (
          <EmptyState compact icon="search" title="No changes found" line="Nothing matches this period and filter. Changes made on the Roles and access page show up here." />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>When</th><th>Change</th><th>Made by</th><th>For</th><th>Details</th><th>Risk</th><th>Why?</th></tr></thead>
              <tbody>
                {shown.map((c) => (
                  <tr key={c.id}>
                    <td>{when(c.at)}</td>
                    <td>{label(c.kind)}</td>
                    <td>{c.actor || 'System'}</td>
                    <td>{c.target || '-'}</td>
                    <td className="muted">{what(c) || '-'}</td>
                    <td><span className={`badge ${c.risk === 'high' ? 'overdue' : c.risk === 'medium' ? 'due' : ''}`}>{c.risk}</span></td>
                    <td className="muted">{c.why}</td>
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
