import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import PromiseGraph from '@/components/PromiseGraph';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Promise Keeper (migration 5420): every dated promise made to customers, from quotes, field jobs, repairs and
// projects, in one list ordered by date, with a track record of how many recent promises were kept on time.

export default function Promises() {
  return <AppShell><PromisesApp /></AppShell>;
}

type Kind = 'quote' | 'job' | 'repair' | 'milestone' | 'project';
type Item = { kind: Kind; id: string; ref: string; what: string; customer: string | null; due: string;
  days_left: number; state: 'late' | 'today' | 'soon'; amount: number | null; link: string };
type Track = { due: number; kept: number; kept_pct: number | null; by_kind: Partial<{ [k in Kind]: { due: number; kept: number } }> };
type Report = { today: string; days: number; late: number; due_today: number; soon: number; items: Item[]; record: Track };

const KIND_LABEL: { [k in Kind]: string } = {
  quote: 'Quote', job: 'Field job', repair: 'Repair', milestone: 'Project milestone', project: 'Project'
};
const LOOK_AHEAD = [7, 14, 30, 60];

function when(it: Item) {
  if (it.state === 'today') return 'Today';
  if (it.state === 'late') return `${-it.days_left} day${it.days_left === -1 ? '' : 's'} late`;
  return `In ${it.days_left} day${it.days_left === 1 ? '' : 's'}`;
}

function PromisesApp() {
  const [days, setDays] = useState(14);
  const [kind, setKind] = useState<Kind | ''>('');
  const [r, setR] = useState<Report | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    setR(null);
    try { setR(await rpc<Report>('analytics', 'promises', { p_days: days })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [days]);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head"><div>
      <h1><NewTag />Promises</h1>
      <p className="muted">Every date you gave a customer, from quotes, field jobs, repairs and projects, in one list. Late ones come first, so nothing slips quietly.</p>
    </div></div>
  );
  if (error) return <div className="stack"><CrmNav />{head}<ErrorNotice title="Promises didn’t load" message={error} onRetry={load} /></div>;
  if (!r) return <div className="stack"><CrmNav />{head}<SkeletonTable rows={6} columns={5} /></div>;

  const rows = kind ? r.items.filter((x) => x.kind === kind) : r.items;
  const rec = r.record;
  return (
    <div className="stack">
      <CrmNav />
      {head}
      <section className="stats">
        <div className="card"><div className="muted small">Late</div><strong className={r.late > 0 ? 'text-danger' : ''}>{r.late}</strong></div>
        <div className="card"><div className="muted small">Due today</div><strong>{r.due_today}</strong></div>
        <div className="card"><div className="muted small">Due in the next {r.days} days</div><strong>{r.soon}</strong></div>
        <div className="card"><div className="muted small">Kept on time, last 90 days</div>
          <strong>{rec.kept_pct === null ? '—' : `${rec.kept_pct}%`}</strong>
          {rec.due > 0 && <div className="muted small">{rec.kept} of {rec.due} promises</div>}
        </div>
      </section>
      <div className="row" style={{ gap: 16, flexWrap: 'wrap', alignItems: 'end' }}>
        <label>Look ahead{' '}
          <select value={days} onChange={(e) => setDays(Number(e.target.value))}>
            {LOOK_AHEAD.map((d) => <option key={d} value={d}>{d} days</option>)}
          </select>
        </label>
        <label>Show{' '}
          <select value={kind} onChange={(e) => setKind(e.target.value as Kind | '')}>
            <option value="">Everything</option>
            {(Object.keys(KIND_LABEL) as Kind[]).map((k) => <option key={k} value={k}>{KIND_LABEL[k]}s</option>)}
          </select>
        </label>
      </div>
      {rows.length === 0 ? (
        <EmptyState title="No promises due" line={`Nothing is late, and nothing you promised a customer falls in the next ${r.days} days.`} />
      ) : (
        <div className="table-wrap"><table>
          <thead><tr><th>When</th><th>Promise</th><th>Customer</th><th>Type</th><th>Date</th><th className="num">Value</th></tr></thead>
          <tbody>{rows.map((x) => (
            <tr key={`${x.kind}-${x.id}`}>
              <td>{x.state === 'soon' ? when(x) : <span className={`badge ${x.state === 'late' ? 'failed' : 'pending'}`}>{when(x)}</span>}</td>
              <td><Link href={x.link}>{x.what}</Link><div className="muted small">{x.ref}</div></td>
              <td>{x.customer || <span className="muted">—</span>}</td>
              <td>{KIND_LABEL[x.kind]}</td>
              <td>{formatDate(x.due)}</td>
              <td className="num">{x.amount === null ? '—' : money(x.amount)}</td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
      <PromiseGraph days={days} />
      {rec.due > 0 && (
        <p className="muted small">
          Track record by type: {(Object.keys(rec.by_kind) as Kind[]).map((k) => `${KIND_LABEL[k]}s ${rec.by_kind[k]!.kept} of ${rec.by_kind[k]!.due}`).join(' · ')}.
          A promise counts as kept when the work was done on or before the date given.
        </p>
      )}
    </div>
  );
}
