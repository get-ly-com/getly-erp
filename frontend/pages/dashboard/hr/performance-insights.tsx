import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import { SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { rpc } from '@/lib/db';

// Performance insights: rating fairness across reviewers, each person's trend, and a suggested raise from ratings.
// Read only; every row says why. Server side: hr.pi8122_* in migration 8122.
export default function PerformanceInsights() {
  return <AppShell><InsightsApp /></AppShell>;
}

type Cycle = { id: string; name: string; status: string };
type Reviewer = { reviewer: string; rated: number; average: number; others: number | null; gap: number | null; self_gap: number | null; flag: string; why: string };
type Calibration = { overall: number | null; rated: number; spread: Record<string, number> | null; reviewers: Reviewer[] };
type Trend = { id: string; name: string; job_title: string | null; history: { cycle: string; rating: number }[]; latest: number | null; trend: string; watch: boolean; why: string };
type PayRow = { id: string; name: string; job_title: string | null; rating: number; pay_type: string | null; pay: number | null; position: number | null; suggested_pct: number; suggested_pay: number | null; why: string };
type Tab = 'trends' | 'calibration' | 'pay';

const FLAGS: Record<string, { label: string; badge: string }> = {
  generous: { label: 'Rates high', badge: 'draft' }, tough: { label: 'Rates low', badge: 'draft' },
  flat: { label: 'Everyone the same', badge: 'overdue' }, in_line: { label: 'In line', badge: 'paid' }, too_few: { label: 'Too few to judge', badge: '' }
};
const TRENDS: Record<string, string> = { up: 'Going up', down: 'Going down', steady: 'Steady', new: 'First rating' };
const money = (n: number | null) => (n == null ? '—' : n.toLocaleString(undefined, { maximumFractionDigits: 0 }));

function InsightsApp() {
  const [tab, setTab] = useState<Tab>('trends');
  const [isAdmin, setIsAdmin] = useState(false);
  const [cycles, setCycles] = useState<Cycle[]>([]);
  const [cycle, setCycle] = useState('');
  const [trends, setTrends] = useState<Trend[] | null>(null);
  const [cal, setCal] = useState<Calibration | null>(null);
  const [pay, setPay] = useState<PayRow[] | null>(null);
  const [error, setError] = useState('');

  const loadBase = useCallback(() => {
    setError('');
    Promise.all([rpc('hr', 'appraisals_overview'), rpc<Trend[]>('hr', 'pi8122_trends')])
      .then(([overview, rows]) => {
        setIsAdmin(!!overview.is_admin);
        const list: Cycle[] = (overview.cycles || []).filter((c: Cycle) => c.status !== 'draft');
        setCycles(list);
        setCycle((current) => current || list[0]?.id || '');
        setTrends(rows || []);
      })
      .catch((err) => setError(err.message));
  }, []);
  useEffect(() => { loadBase(); }, [loadBase]);

  useEffect(() => {
    if (!isAdmin || !cycle) return;
    setCal(null); setPay(null);
    if (tab === 'calibration') rpc<Calibration>('hr', 'pi8122_calibration', { p_cycle: cycle }).then(setCal).catch((err) => setError(err.message));
    if (tab === 'pay') rpc<PayRow[]>('hr', 'pi8122_pay_link', { p_cycle: cycle }).then((r) => setPay(r || [])).catch((err) => setError(err.message));
  }, [tab, cycle, isAdmin]);

  const watch = (trends || []).filter((t) => t.watch).length;

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Performance insights</h1>
          <p className="muted">How ratings move over time, whether reviewers rate fairly, and what each rating could mean for pay. Nothing here changes a record.</p>
        </div>
      </div>

      <div className="report-filters">
        <Segmented label="Insight" value={tab} onChange={setTab} options={[
          { value: 'trends', label: watch ? `Trends (${watch} to watch)` : 'Trends' },
          { value: 'calibration', label: 'Fair ratings', disabled: !isAdmin },
          { value: 'pay', label: 'Pay link', disabled: !isAdmin }
        ]} />
        {tab !== 'trends' && cycles.length > 0 && (
          <label>Review cycle<select value={cycle} onChange={(e) => setCycle(e.target.value)}>
            {cycles.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
          </select></label>
        )}
      </div>

      {error ? <ErrorNotice message={error} onRetry={loadBase} /> : !trends ? <SkeletonTable rows={5} columns={4} /> : tab === 'trends' ? (
        trends.length === 0 ? (
          <div className="card"><EmptyState icon="trending_up" title="No one to show" line="You see trends for the people who report to you. Owners and admins see everyone." /></div>
        ) : (
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Person</th><th>Last ratings</th><th>Trend</th><th>Why</th></tr></thead>
              <tbody>
                {trends.map((t) => (
                  <tr key={t.id}>
                    <td className="wrap"><Link href={`/dashboard/hr/employee/${t.id}`}><strong>{t.name}</strong></Link>{t.job_title && <div className="muted small">{t.job_title}</div>}</td>
                    <td>{t.history.length ? t.history.map((h) => h.rating).join(' → ') : <span className="muted">None yet</span>}</td>
                    <td>{t.watch ? <span className="badge overdue">Watch</span> : <span className="muted">{TRENDS[t.trend] || t.trend}</span>}</td>
                    <td className="wrap muted small">{t.why}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )
      ) : !cycles.length ? (
        <div className="card"><EmptyState icon="event" title="No review cycles yet" line="Launch a review cycle on the Appraisals page first." action={{ label: 'Open Appraisals', href: '/dashboard/hr/appraisals' }} /></div>
      ) : tab === 'calibration' ? (
        !cal ? <SkeletonTable rows={4} columns={5} /> : cal.rated === 0 ? (
          <div className="card"><EmptyState icon="balance" title="No finished ratings in this cycle" line="Once managers finish their reviews, you can compare how each one rates." /></div>
        ) : (
          <>
            <div className="stats">
              <div className="card"><div className="stat-label">Finished ratings</div><div className="stat-value">{cal.rated}</div></div>
              <div className="card"><div className="stat-label">Company average</div><div className="stat-value">{cal.overall}</div></div>
              <div className="card"><div className="stat-label">Spread (1 to 5)</div><div className="stat-value small">{[1, 2, 3, 4, 5].map((r) => cal.spread?.[String(r)] || 0).join(' · ')}</div></div>
            </div>
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Reviewer</th><th>Rated</th><th>Their average</th><th>Others</th><th>Check</th><th>Why</th></tr></thead>
                <tbody>
                  {cal.reviewers.map((r) => (
                    <tr key={r.reviewer}>
                      <td>{r.reviewer}</td><td>{r.rated}</td><td>{r.average}</td><td>{r.others ?? '—'}</td>
                      <td><span className={`badge ${FLAGS[r.flag]?.badge || ''}`}>{FLAGS[r.flag]?.label || r.flag}</span></td>
                      <td className="wrap muted small">{r.why}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </>
        )
      ) : !pay ? <SkeletonTable rows={4} columns={6} /> : pay.length === 0 ? (
        <div className="card"><EmptyState icon="payments" title="No finished ratings in this cycle" line="Suggested raises appear once managers finish their reviews." /></div>
      ) : (
        <>
          <p className="notice" role="status">Suggestions only: rating 5 gives 6%, 4 gives 4%, 3 gives 2.5%, lower gives 0%. One point is added for strong performers paid under others in the same job, and taken off for anyone paid well above.</p>
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Person</th><th>Rating</th><th>Pay now</th><th>Against same job</th><th>Suggested raise</th><th>New pay</th><th>Why</th></tr></thead>
              <tbody>
                {pay.map((p) => (
                  <tr key={p.id}>
                    <td className="wrap"><strong>{p.name}</strong>{p.job_title && <div className="muted small">{p.job_title}</div>}</td>
                    <td>{p.rating}</td>
                    <td>{money(p.pay)}{p.pay_type === 'hourly' ? ' an hour' : ''}</td>
                    <td>{p.position == null ? '—' : `${Math.round(p.position * 100)}%`}</td>
                    <td><strong>{p.suggested_pct}%</strong></td>
                    <td>{money(p.suggested_pay)}</td>
                    <td className="wrap muted small">{p.why}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}
    </div>
  );
}
