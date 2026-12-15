import { Fragment, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import CompNav from '@/components/CompNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton, { SkeletonText } from '@/components/Skeleton';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Pay analytics (8140): payroll by department and grade, who sits below, inside or above their band, the widest-paid
// roles, and a rule-based "might leave over pay" score with the reasons for each person. Rules only, no AI.

type Analytics = {
  currency: string; as_of: string;
  totals: { people: number; payroll: number; average: number | null; median: number | null; avg_compa: number | null;
    below_band: number; in_band: number; above_band: number; no_band: number; cost_to_band_min: number; vesting_people: number };
  departments: { name: string; people: number; payroll: number; average: number; avg_compa: number | null; share_pct: number | null }[];
  grades: { grade: string; people: number; payroll: number; average: number; avg_compa: number | null; below: number; above: number }[];
  wide_roles: { role: string; people: number; low: number; high: number; spread_pct: number | null }[];
};
type Retention = {
  currency: string; high: number; medium: number; low: number; payroll_at_risk: number;
  people: { employee_id: string; name: string; job_title: string | null; department: string | null; annual: number;
    compa: number | null; score: number; level: 'high' | 'medium' | 'low'; reasons: { points: number; why: string }[] }[];
};

const LEVEL: Record<string, string> = { high: 'High', medium: 'Medium', low: 'Low' };
const compa = (n: number | null) => (n === null || n === undefined ? '—' : Number(n).toFixed(2));

export default function CompAnalyticsPage() {
  return <AppShell><CompAnalytics /></AppShell>;
}

function CompAnalytics() {
  const [data, setData] = useState<Analytics | null>(null);
  const [risk, setRisk] = useState<Retention | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<string | null>(null);
  const [showAll, setShowAll] = useState(false);

  const load = useCallback(async () => {
    try {
      const [a, r] = await Promise.all([
        rpc<Analytics>('comp', 'ca8140_analytics'),
        rpc<Retention>('comp', 'ca8140_retention')
      ]);
      setData(a); setRisk(r); setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  if (error) return <div className="stack"><CompNav /><ErrorNotice title="Could not load pay analytics" message={error} onRetry={() => { setError(''); load(); }} /></div>;
  if (!data || !risk) return <div className="stack"><CompNav /><div className="card"><Skeleton width={240} height={26} /><SkeletonText lines={6} /></div></div>;

  const cur = (v: number | null | undefined) => (v === null || v === undefined ? '—' : money(Number(v), data.currency));
  const t = data.totals;
  const people = showAll ? risk.people : risk.people.slice(0, 15);

  return (
    <div className="stack">
      <CompNav />
      <div className="page-head">
        <div>
          <h1>Pay analytics</h1>
          <p className="muted">Where the payroll goes, how people sit in their pay band, and who might leave over pay. Current staff only.</p>
        </div>
      </div>

      {t.people === 0 ? (
        <EmptyState icon="users" title="No pay to analyse yet" line="Add pay to your employees in HR and give them a grade on the Pay bands page."
          action={{ label: 'Go to pay bands', href: '/dashboard/compensation' }} />
      ) : (
        <>
          <div className="stats">
            <div className="card"><span className="stat-label">Yearly payroll</span><span className="stat-value">{cur(t.payroll)}</span><span className="muted">{t.people} people</span></div>
            <div className="card"><span className="stat-label">Middle pay</span><span className="stat-value">{cur(t.median)}</span><span className="muted">average {cur(t.average)}</span></div>
            <div className="card"><span className="stat-label">Below their band</span><span className="stat-value">{t.below_band}</span><span className="muted">{cur(t.cost_to_band_min)} a year to lift them</span></div>
            <div className="card"><span className="stat-label">Above their band</span><span className="stat-value">{t.above_band}</span><span className="muted">{t.in_band} inside, {t.no_band} with no band</span></div>
          </div>

          <section className="card">
            <h2 style={{ marginTop: 0 }}>By department</h2>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Department</th><th className="num">People</th><th className="num">Yearly pay</th><th className="num">Share</th><th className="num">Average</th><th className="num" title="Pay divided by the middle of the band. 1.00 is right on the middle.">Band position</th></tr></thead>
                <tbody>
                  {data.departments.map((d) => (
                    <tr key={d.name}><td>{d.name}</td><td className="num">{d.people}</td><td className="num">{cur(d.payroll)}</td>
                      <td className="num">{d.share_pct ?? '—'}%</td><td className="num">{cur(d.average)}</td><td className="num">{compa(d.avg_compa)}</td></tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>

          <section className="card">
            <h2 style={{ marginTop: 0 }}>By grade</h2>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Grade</th><th className="num">People</th><th className="num">Yearly pay</th><th className="num">Average</th><th className="num">Band position</th><th className="num">Below band</th><th className="num">Above band</th></tr></thead>
                <tbody>
                  {data.grades.map((g) => (
                    <tr key={g.grade}><td>{g.grade}</td><td className="num">{g.people}</td><td className="num">{cur(g.payroll)}</td>
                      <td className="num">{cur(g.average)}</td><td className="num">{compa(g.avg_compa)}</td><td className="num">{g.below}</td><td className="num">{g.above}</td></tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>

          {data.wide_roles.length > 0 && (
            <section className="card">
              <h2 style={{ marginTop: 0 }}>Roles with the widest pay range</h2>
              <p className="muted" style={{ marginTop: 0 }}>Roles with 3 or more people. A wide range can be fair (experience) or a sign to look closer.</p>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Role</th><th className="num">People</th><th className="num">Lowest</th><th className="num">Highest</th><th className="num">Range</th></tr></thead>
                  <tbody>
                    {data.wide_roles.map((w) => (
                      <tr key={w.role}><td>{w.role}</td><td className="num">{w.people}</td><td className="num">{cur(w.low)}</td><td className="num">{cur(w.high)}</td><td className="num">{w.spread_pct ?? '—'}%</td></tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </section>
          )}

          <section className="card" id="retention">
            <h2 style={{ marginTop: 0 }}>Who might leave over pay</h2>
            <p className="muted" style={{ marginTop: 0 }}>
              A score from 0 to 100 built from simple rules: pay against the band and against peers, equity still vesting,
              time in the job and time since the last pay review. Open a row to see why. It never uses gender, age or nationality.
            </p>
            <div className="stats">
              <div className="card"><span className="stat-label">High</span><span className="stat-value">{risk.high}</span><span className="muted">{cur(risk.payroll_at_risk)} of yearly pay</span></div>
              <div className="card"><span className="stat-label">Medium</span><span className="stat-value">{risk.medium}</span></div>
              <div className="card"><span className="stat-label">Low</span><span className="stat-value">{risk.low}</span></div>
            </div>
            {risk.people.length === 0 ? (
              <EmptyState tone="done" compact icon="check" title="Nobody stands out" line="No one meets any of the pay rules for leaving risk." />
            ) : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Person</th><th>Department</th><th className="num">Yearly pay</th><th className="num">Band position</th><th className="num">Score</th><th>Level</th><th /></tr></thead>
                  <tbody>
                    {people.map((p) => (
                      <Fragment key={p.employee_id}>
                        <tr>
                          <td>{p.name}{p.job_title && <div className="muted">{p.job_title}</div>}</td>
                          <td>{p.department || '—'}</td>
                          <td className="num">{cur(p.annual)}</td>
                          <td className="num">{compa(p.compa)}</td>
                          <td className="num">{p.score}</td>
                          <td><span className={`badge ${p.level === 'high' ? 'danger' : p.level === 'medium' ? 'warn' : ''}`}>{LEVEL[p.level]}</span></td>
                          <td><button type="button" className="ghost small" aria-expanded={open === p.employee_id}
                            onClick={() => setOpen(open === p.employee_id ? null : p.employee_id)}>Why?</button></td>
                        </tr>
                        {open === p.employee_id && (
                          <tr>
                            <td colSpan={7}>
                              <ul style={{ margin: 0 }}>
                                {p.reasons.map((r) => <li key={r.why}>{r.why} <span className="muted">(+{r.points})</span></li>)}
                              </ul>
                            </td>
                          </tr>
                        )}
                      </Fragment>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
            {risk.people.length > 15 && (
              <button type="button" className="ghost" onClick={() => setShowAll(!showAll)}>{showAll ? 'Show fewer' : `Show all ${risk.people.length}`}</button>
            )}
          </section>
        </>
      )}
    </div>
  );
}
