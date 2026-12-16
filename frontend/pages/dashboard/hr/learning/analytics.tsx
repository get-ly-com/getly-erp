import Link from 'next/link';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';

// Learning analytics: how training is going, from courses, assignments, quiz attempts and certificates already kept.
// Read only (migration 8132).
export default function LearningAnalytics() {
  return <AppShell><AnalyticsApp /></AppShell>;
}

const pct = (v: number | null | undefined) => (v === null || v === undefined ? '-' : `${v}%`);

function AnalyticsApp() {
  const [months, setMonths] = useState(12);
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');

  const load = async (m = months) => {
    try {
      setData(await rpc('learning', 'analytics', { p_months: m }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(months); }, [months]);

  const peak = Math.max(1, ...(data?.by_month || []).map((m: any) => Math.max(m.done, m.given)));

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Learning analytics</h1>
          <p className="muted">How much training is being finished, how often it is on time, and how people score.</p>
        </div>
        <div className="row-actions">
          <label className="inline">Months shown
            <select value={months} onChange={(e) => setMonths(Number(e.target.value))}>
              {[3, 6, 12, 24].map((m) => <option key={m} value={m}>{m}</option>)}
            </select>
          </label>
          <Link className="button" href="/dashboard/hr/learning">All training</Link>
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={() => load()} />}

      {!data ? <><SkeletonStats count={4} /><SkeletonTable rows={4} columns={5} /></> : data.totals.given === 0 ? (
        <div className="card"><EmptyState icon="check" title="No training given yet" line="Give a course to people and the figures show up here." /></div>
      ) : (
        <>
          <div className="stats">
            <div className="card"><div className="stat-label">Finished</div><div className="stat-value">{data.totals.done} of {data.totals.given}</div></div>
            <div className="card"><div className="stat-label">Finished on time</div><div className="stat-value">{pct(data.totals.on_time_pct)}</div></div>
            <div className="card"><div className="stat-label">Overdue now</div><div className="stat-value">{data.totals.overdue}</div></div>
            <div className="card"><div className="stat-label">Average days to finish</div><div className="stat-value">{data.totals.avg_days ?? '-'}</div></div>
            <div className="card"><div className="stat-label">Average quiz score</div><div className="stat-value">{pct(data.quiz.avg_score)}</div></div>
            <div className="card"><div className="stat-label">Passed quiz first time</div><div className="stat-value">{pct(data.quiz.first_try_pass_pct)}</div></div>
            <div className="card"><div className="stat-label">Certificates in date</div><div className="stat-value">{data.certificates_active}</div></div>
          </div>

          <div className="card">
            <h2>Each month</h2>
            <p className="muted small">Dark bar: courses finished. Light bar: courses given.</p>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Month</th><th>Given</th><th>Finished</th><th style={{ width: '50%' }} /></tr></thead>
                <tbody>
                  {data.by_month.map((m: any) => (
                    <tr key={m.month}>
                      <td>{m.month}</td>
                      <td className="num">{m.given}</td>
                      <td className="num">{m.done}</td>
                      <td aria-hidden="true">
                        <div style={{ background: 'var(--border, #e5e7eb)', height: 6, width: `${(m.given / peak) * 100}%`, borderRadius: 3 }} />
                        <div style={{ background: 'var(--accent, #2563eb)', height: 6, width: `${(m.done / peak) * 100}%`, borderRadius: 3, marginTop: 2 }} />
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>

          <div className="card">
            <h2>By course</h2>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Course</th><th className="num">Given</th><th className="num">Finished</th><th className="num">Finished %</th><th className="num">Overdue</th><th className="num">Average score</th></tr></thead>
                <tbody>
                  {data.by_course.map((c: any) => (
                    <tr key={c.id}>
                      <td><Link href={`/dashboard/hr/learning/${c.id}`}>{c.title}</Link></td>
                      <td className="num">{c.given}</td>
                      <td className="num">{c.done}</td>
                      <td className="num">{pct(c.done_pct)}</td>
                      <td className="num">{c.overdue ? <span className="badge overdue">{c.overdue}</span> : 0}</td>
                      <td className="num">{pct(c.avg_score)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>

          <div className="card">
            <h2>By department</h2>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Department</th><th className="num">Given</th><th className="num">Finished</th><th className="num">Finished %</th><th className="num">Overdue</th></tr></thead>
                <tbody>
                  {data.by_department.map((d: any) => (
                    <tr key={d.department}>
                      <td>{d.department}</td>
                      <td className="num">{d.given}</td>
                      <td className="num">{d.done}</td>
                      <td className="num">{pct(d.done_pct)}</td>
                      <td className="num">{d.overdue}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>
        </>
      )}
    </div>
  );
}
