import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import HrNav from '@/components/HrNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import s from '@/styles/people.module.css';

export default function Goals() {
  return <AppShell><GoalsApp /></AppShell>;
}

function GoalsApp() {
  const [team, setTeam] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [all, setAll] = useState(false);

  const load = () => { setError(''); rpc('hr', 'goals_team').then(setTeam).catch((err) => setError(err.message)); };
  useEffect(() => { load(); }, []);

  const withGoals = (team || []).filter((row) => row.goals > 0);
  const shown = all ? team || [] : withGoals;
  const totalGoals = withGoals.reduce((sum, row) => sum + row.goals, 0);
  const atRisk = withGoals.reduce((sum, row) => sum + row.at_risk, 0);
  const done = withGoals.reduce((sum, row) => sum + row.done, 0);
  const average = withGoals.length ? Math.round(withGoals.reduce((sum, row) => sum + Number(row.progress), 0) / withGoals.length) : 0;

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Goals</h1>
          <p className="muted">How everyone is doing on their goals. Open a person to add goals or check in.</p>
        </div>
      </div>

      {error ? <ErrorNotice message={error} onRetry={() => load()} /> : !team ? <><SkeletonStats count={4} /><SkeletonTable rows={5} columns={5} /></> : (
        <>
          <div className="stats">
            <div className="card"><div className="stat-label">Goals</div><div className="stat-value">{totalGoals}</div></div>
            <div className="card"><div className="stat-label">Average progress</div><div className="stat-value">{average}%</div></div>
            <div className="card"><div className="stat-label">At risk or off track</div><div className="stat-value">{atRisk}</div></div>
            <div className="card"><div className="stat-label">Done</div><div className="stat-value">{done}</div></div>
          </div>

          <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
            <input type="checkbox" checked={all} onChange={(e) => setAll(e.target.checked)} /> Show people without goals too
          </label>
          <p className="sr-only" role="status" aria-live="polite">{`${shown.length} ${shown.length === 1 ? 'person' : 'people'} shown`}</p>

          {shown.length === 0 ? (
            <div className="card">
              <EmptyState icon="check" title="No goals yet" line="Open someone on the People page and add a goal in their Goals tab." />
            </div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Person</th><th>Goals</th><th>Progress</th><th>At risk</th><th>Done</th></tr></thead>
                <tbody>
                  {shown.map((row) => (
                    <tr key={row.employee_id}>
                      <td className="wrap">
                        <Link href={`/saas/hr/employee/${row.employee_id}?tab=goals`}><strong>{row.name || 'No name'}</strong></Link>
                        {row.job_title && <div className="muted small">{row.job_title}</div>}
                      </td>
                      <td>{row.goals}</td>
                      <td style={{ minWidth: 160 }}>
                        {row.goals ? (
                          <>
                            <div className={s.progress} aria-label={`${Math.round(row.progress)}% on average`}><span style={{ width: `${row.progress}%` }} /></div>
                            <div className="muted small">{Math.round(row.progress)}%</div>
                          </>
                        ) : <span className="muted">No goals</span>}
                      </td>
                      <td>{row.at_risk ? <span className="badge overdue">{row.at_risk}</span> : <span className="muted">0</span>}</td>
                      <td>{row.done}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}
    </div>
  );
}
