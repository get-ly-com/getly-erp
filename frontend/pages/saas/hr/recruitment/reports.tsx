import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import HrNav from '@/components/HrNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

export default function HiringReports() {
  return <AppShell><ReportsApp /></AppShell>;
}

type Report = {
  from: string; to: string; applicants: number; hires: number;
  time_to_hire_days: number | null; time_to_hire_median: number | null;
  offers_decided: number; offers_open: number; offers_accepted: number; offer_acceptance: number | null;
  stages: { stage: string; label: string; entered: number | null; still_here: number | null; avg_days: number | null }[];
  sources: { source: string; applicants: number; hires: number; conversion: number | null }[];
  jobs: { id: string; title: string; status: string; openings: number; applied: number; screening: number; interview: number;
    offer: number; hired: number; rejected: number; time_to_hire_days: number | null; days_open: number | null }[];
};

const SOURCES: Record<string, string> = { careers: 'Careers page', referral: 'Employee referral', added: 'Added by the team' };
const RANGES = [
  { key: '90', label: 'Last 90 days', days: 90 },
  { key: '180', label: 'Last 6 months', days: 182 },
  { key: '365', label: 'Last 12 months', days: 365 },
  { key: 'all', label: 'All time', days: 365 * 20 }
];

const isoDaysAgo = (days: number) => {
  const d = new Date();
  d.setDate(d.getDate() - days);
  return d.toISOString().slice(0, 10);
};
const days = (n: number | null | undefined) => (n === null || n === undefined ? '—' : `${Number(n).toFixed(1)} days`);
const pct = (n: number | null | undefined) => (n === null || n === undefined ? '—' : `${Math.round(Number(n) * 100)}%`);

function ReportsApp() {
  const [range, setRange] = useState('365');
  const [data, setData] = useState<Report | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    const chosen = RANGES.find((r) => r.key === range)!;
    setData(null);
    rpc<Report>('hr', 'hiring_report', { p_from: isoDaysAgo(chosen.days), p_to: isoDaysAgo(0) })
      .then((d) => { setData(d); setError(''); })
      .catch((err) => setError(err.message));
  }, [range]);

  const maxEntered = data ? Math.max(1, ...data.stages.map((s) => Number(s.entered || 0))) : 1;

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <div className="muted small"><Link href="/saas/hr/recruitment">Recruitment</Link> / Reports</div>
          <h1 style={{ margin: '4px 0' }}>Hiring reports</h1>
          <p className="muted">How fast you hire, where people get stuck, and which sources bring in the people you hire. Counts people who applied in the period.</p>
        </div>
        <div className="tabs" role="tablist">
          {RANGES.map((r) => (
            <button key={r.key} role="tab" aria-selected={range === r.key} className={range === r.key ? 'active' : ''} onClick={() => setRange(r.key)}>{r.label}</button>
          ))}
        </div>
      </div>

      {error && <ErrorNotice message={error} />}
      {!data ? (!error && <><SkeletonStats count={4} /><SkeletonTable rows={4} columns={6} /></>) : data.applicants === 0 ? (
        <div className="card"><EmptyState icon="chart" title="Nothing to report yet" line="Once people apply for your jobs, their progress shows up here." /></div>
      ) : (
        <>
          <div className="stats">
            <div className="card"><div className="stat-label">Time to hire (average)</div><div className="stat-value">{days(data.time_to_hire_days)}</div>
              <div className="muted small">Median {days(data.time_to_hire_median)} · from applying to hired</div></div>
            <div className="card"><div className="stat-label">Hires</div><div className="stat-value">{data.hires}</div>
              <div className="muted small">From {data.applicants} applicants ({pct(data.applicants ? data.hires / data.applicants : null)})</div></div>
            <div className="card"><div className="stat-label">Offer acceptance</div><div className="stat-value">{pct(data.offer_acceptance)}</div>
              <div className="muted small">{data.offers_accepted} of {data.offers_decided} decided offers · {data.offers_open} still open</div></div>
          </div>

          <div className="card stack">
            <h2 style={{ margin: 0 }}>Time in each stage</h2>
            <p className="muted" style={{ margin: 0 }}>Average days people spend in a stage before moving on. People still in a stage count up to today.</p>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Stage</th><th>Reached</th><th className="num">People</th><th className="num">Still there</th><th className="num">Average time</th></tr></thead>
                <tbody>
                  {data.stages.map((s) => (
                    <tr key={s.stage}>
                      <td><strong>{s.label}</strong></td>
                      <td style={{ width: '35%' }}>
                        <div style={{ background: 'var(--line)', borderRadius: 4, height: 8 }}>
                          <div style={{ width: `${(Number(s.entered || 0) / maxEntered) * 100}%`, background: 'var(--accent)', height: 8, borderRadius: 4 }} />
                        </div>
                      </td>
                      <td className="num">{s.entered || 0}</td>
                      <td className="num">{s.still_here || 0}</td>
                      <td className="num">{days(s.avg_days)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>

          <div className="card stack">
            <h2 style={{ margin: 0 }}>Source of hire</h2>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Source</th><th className="num">Applicants</th><th className="num">Hired</th><th className="num">Hire rate</th></tr></thead>
                <tbody>
                  {data.sources.map((s) => (
                    <tr key={s.source}>
                      <td>{SOURCES[s.source] || s.source}</td>
                      <td className="num">{s.applicants}</td>
                      <td className="num">{s.hires}</td>
                      <td className="num">{pct(s.conversion)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <p className="muted small" style={{ margin: 0 }}>Referrals come from the <Link href="/saas/hr/recruitment/referrals">Referrals</Link> page.</p>
          </div>

          <div className="card stack">
            <h2 style={{ margin: 0 }}>Pipeline by job</h2>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Job</th><th className="num">Applied</th><th className="num">Screening</th><th className="num">Interview</th><th className="num">Offer</th>
                  <th className="num">Hired</th><th className="num">Not moving on</th><th className="num">Time to hire</th><th className="num">Open for</th></tr></thead>
                <tbody>
                  {data.jobs.map((j) => (
                    <tr key={j.id}>
                      <td className="wrap"><Link href={`/saas/hr/recruitment/${j.id}`}><strong>{j.title}</strong></Link>
                        <div className="muted small">{j.status === 'open' ? 'Open' : j.status === 'closed' ? 'Closed' : 'Draft'} · {j.hired} of {j.openings} hired</div></td>
                      <td className="num">{j.applied}</td>
                      <td className="num">{j.screening}</td>
                      <td className="num">{j.interview}</td>
                      <td className="num">{j.offer}</td>
                      <td className="num">{j.hired}</td>
                      <td className="num">{j.rejected}</td>
                      <td className="num">{days(j.time_to_hire_days)}</td>
                      <td className="num">{j.days_open === null ? '—' : `${j.days_open} days`}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <p className="muted small" style={{ margin: 0 }}>Counts people by the stage they are in now, for {formatDate(data.from)} to {formatDate(data.to)}.</p>
          </div>
        </>
      )}
    </div>
  );
}
