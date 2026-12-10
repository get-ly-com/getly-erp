import Link from 'next/link';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import AnalyticsNav from '@/components/AnalyticsNav';
import { SortTh, useSort } from '@/components/AccountingKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';

// Process timing (migration 1650): how long each step of purchasing, expense claims, support tickets and leave
// requests takes, worked out from dates already on the records. Stuck cases, the step holding the most waiting
// time, rule-based suggestions and the period before. If the function is missing or refused, the page says so.

type Step = { step: number; name: string; done: number; median_hours: number | null; p90_hours: number | null; prev_done: number;
  prev_median_hours: number | null; stuck_after_hours: number | null; open: number; stuck: number | null; rework: number;
  entered: number; wait_hours: number; share_pct?: number };
type Stuck = { step: number; step_name: string; id: string; label: string; link: string; waiting_hours: number; usual_hours: number;
  amount: number | null; holder: string | null };
type Result = { process: string; days: number; show_money: boolean; steps: Step[]; bad_dates: number; bottleneck: Step | null;
  stuck: Stuck[]; holders: { holder: string; open: number; oldest_hours: number }[];
  recommendations: { step: number; kind: string; text: string }[]; not_available: string };

const PROCESSES = [
  { key: 'purchase', label: 'Purchase to pay' },
  { key: 'expense', label: 'Expense claims' },
  { key: 'support', label: 'Support tickets' },
  { key: 'leave', label: 'Leave requests' }
];

const time = (h: number | null | undefined) => {
  if (h === null || h === undefined) return '—';
  if (h < 1) return 'Under 1 hour';
  if (h < 48) return `${Math.round(h)} hours`;
  return `${(h / 24).toFixed(1)} days`;
};

const change = (now: number | null, prev: number | null) => {
  if (now === null || prev === null || prev === 0) return '';
  const pct = Math.round(((now - prev) / prev) * 100);
  return pct === 0 ? 'same' : pct < 0 ? `${-pct}% faster` : `${pct}% slower`;
};

export default function ProcessesPage() {
  const [process, setProcess] = useState('purchase');
  const [days, setDays] = useState(90);
  const [data, setData] = useState<Result | null>(null);
  const [failed, setFailed] = useState('');
  const [loading, setLoading] = useState(true);
  const [notice, setNotice] = useState('');
  const [attempt, setAttempt] = useState(0); // bumped by Try again to run the same request once more
  const label = PROCESSES.find((p) => p.key === process)?.label || process;

  useEffect(() => {
    let live = true;
    setLoading(true);
    rpc<Result>('analytics', 'process_mining', { p_process: process, p_days: days })
      .then((r) => {
        if (!live) return;
        setData(r); setFailed('');
        setNotice(`${label}, last ${r.days.toLocaleString()} days: ${r.steps.length.toLocaleString()} steps, ${r.stuck.length.toLocaleString()} stuck now`);
      })
      .catch((e) => { if (live) { setData(null); setFailed(e?.message || 'Not available'); setNotice(''); } })
      .finally(() => { if (live) setLoading(false); });
    return () => { live = false; };
  }, [process, days, attempt, label]);

  return (
    <AppShell>
      <div className="stack">
        <div className="page-head">
          <div>
            <h1>Process timing</h1>
            <p className="muted">How long each step takes, from the dates already on your records. Nothing is estimated.</p>
          </div>
        </div>
        <AnalyticsNav />
        {failed ? (
          <ErrorNotice title="Process timing is not available for your account yet." message={failed} onRetry={() => setAttempt((n) => n + 1)} />
        ) : (
          <>
            <div className="row" role="group" aria-label="Process">
              {PROCESSES.map((p) => (
                <button key={p.key} type="button" className={p.key === process ? 'btn primary' : 'btn'} aria-pressed={p.key === process}
                  onClick={() => setProcess(p.key)}>{p.label}</button>
              ))}
              <select aria-label="Period" value={days} onChange={(e) => setDays(Number(e.target.value))}>
                <option value={30}>Last 30 days vs 30 before</option>
                <option value={90}>Last 90 days vs 90 before</option>
                <option value={180}>Last 180 days vs 180 before</option>
              </select>
              <span className="muted small" role="status" aria-live="polite">{loading ? 'Loading…' : notice}</span>
            </div>
            {loading && !data ? <div className="card" role="status" aria-label="Loading process timing"><SkeletonTable rows={5} columns={9} /></div> : data && (
              <>
                {data.recommendations.length > 0 && (
                  <div className="card">
                    <h2>What the numbers say</h2>
                    <ul>{data.recommendations.map((r, i) => <li key={i}>{r.text}</li>)}</ul>
                  </div>
                )}
                <div className="card table-wrap" aria-busy={loading}>
                  <h2>Steps</h2>
                  {data.steps.length === 0 ? <EmptyState compact icon="schedule" title={`No ${label.toLowerCase()} records yet`} line="Steps and timings appear once records with start and end dates exist." /> : (
                    <table className="table">
                      <thead>
                        <tr><th>Step</th><th className="num">Finished</th><th>Median wait</th><th>Slowest 10% over</th><th>Before</th><th className="num">Waiting now</th><th className="num">Stuck</th><th className="num">Sent back</th><th>Share of waiting</th></tr>
                      </thead>
                      <tbody>
                        {data.steps.map((s) => {
                          const total = data.steps.reduce((a, x) => a + Number(x.wait_hours || 0), 0);
                          const share = total > 0 ? Math.round((100 * Number(s.wait_hours || 0)) / total) : 0;
                          const top = data.bottleneck?.step === s.step;
                          return (
                            <tr key={s.step}>
                              <td>{s.step}. {s.name}{top ? <strong> · bottleneck</strong> : null}</td>
                              <td className="num">{s.done.toLocaleString()}</td>
                              <td>{time(s.median_hours)}</td>
                              <td>{time(s.p90_hours)}</td>
                              <td>{s.prev_done ? `${time(s.prev_median_hours)} (${s.prev_done.toLocaleString()}) ${change(s.median_hours, s.prev_median_hours)}` : '—'}</td>
                              <td className="num">{s.open.toLocaleString()}</td>
                              <td className="num">{s.stuck === null ? <span className="muted" title="Needs 3 finished cases">—</span> : s.stuck.toLocaleString()}</td>
                              <td className="num">{s.rework.toLocaleString()}</td>
                              <td>
                                <span aria-hidden="true" style={{ display: 'inline-block', width: `${share}px`, maxWidth: 100, height: 8, background: top ? 'var(--warn)' : 'var(--accent)', opacity: top ? 0.9 : 0.45, marginRight: 6 }} />
                                {share}%
                              </td>
                            </tr>
                          );
                        })}
                      </tbody>
                    </table>
                  )}
                  <p className="muted small">
                    Finished and median cover the last {data.days} days; Before is the {data.days} days before that. Stuck means waiting longer
                    than 90% of finished cases at that step, and at least a day. {data.not_available}
                    {data.bad_dates > 0 ? ` ${data.bad_dates.toLocaleString()} records with an end date before their start date are left out.` : ''}
                  </p>
                </div>
                <div className="card">
                  <h2>Stuck now</h2>
                  {data.stuck.length === 0
                    ? <EmptyState compact tone="done" icon="check_circle" title="Nothing is stuck" line="Nothing is waiting longer than usual." />
                    : <StuckTable rows={data.stuck} showMoney={data.show_money} />}
                </div>
                {data.holders.length > 0 && (
                  <div className="card">
                    <h2>Who holds waiting cases</h2>
                    <HolderTable rows={data.holders} />
                  </div>
                )}
              </>
            )}
          </>
        )}
      </div>
    </AppShell>
  );
}

// Cases waiting longer than usual, longest wait first until a header is clicked
function StuckTable({ rows, showMoney }: { rows: Stuck[]; showMoney: boolean }) {
  const { sorted, sort, toggle } = useSort<Stuck>(rows, (r, k) => r[k as keyof Stuck]);
  return (
    <div className="table-wrap">
      <table className="table">
        <thead>
          <tr>
            <SortTh sortKey="label" sort={sort} onSort={toggle}>Case</SortTh>
            <SortTh sortKey="step_name" sort={sort} onSort={toggle}>Step</SortTh>
            <SortTh sortKey="waiting_hours" sort={sort} onSort={toggle}>Waiting</SortTh>
            <SortTh sortKey="usual_hours" sort={sort} onSort={toggle}>Usually under</SortTh>
            {showMoney && <SortTh sortKey="amount" sort={sort} onSort={toggle} numeric>Amount</SortTh>}
            <SortTh sortKey="holder" sort={sort} onSort={toggle}>With</SortTh>
          </tr>
        </thead>
        <tbody>
          {sorted.map((c) => (
            <tr key={`${c.step}-${c.id}`}>
              <td><Link href={c.link}>{c.label}</Link></td>
              <td>{c.step_name}</td>
              <td>{time(c.waiting_hours)}</td>
              <td>{time(c.usual_hours)}</td>
              {showMoney && <td className="num">{c.amount === null ? '—' : Number(c.amount).toLocaleString()}</td>}
              <td>{c.holder || '—'}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

type Holder = Result['holders'][number];

function HolderTable({ rows }: { rows: Holder[] }) {
  const { sorted, sort, toggle } = useSort<Holder>(rows, (r, k) => r[k as keyof Holder]);
  return (
    <div className="table-wrap">
      <table className="table">
        <thead>
          <tr>
            <SortTh sortKey="holder" sort={sort} onSort={toggle}>Person</SortTh>
            <SortTh sortKey="open" sort={sort} onSort={toggle} numeric>Waiting</SortTh>
            <SortTh sortKey="oldest_hours" sort={sort} onSort={toggle}>Oldest</SortTh>
          </tr>
        </thead>
        <tbody>{sorted.map((h) => <tr key={h.holder}><td>{h.holder}</td><td className="num">{h.open.toLocaleString()}</td><td>{time(h.oldest_hours)}</td></tr>)}</tbody>
      </table>
    </div>
  );
}
