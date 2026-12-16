import Link from 'next/link';
import { Fragment, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

// Project health (migration 8293): a 0-100 score per active project from plain rules, each point lost explained.

type Reason = { points: number; text: string };
type Row = {
  id: string; name: string; number: string | null; score: number; band: 'healthy' | 'watch' | 'at_risk';
  open_tasks: number; late_tasks: number; plan_end: string | null; end_date: string | null; finish_chance: number | null;
  hours: number; budget_hours: number | null; why: Reason[];
};
type Board = { rows: Row[]; how: string };

const BAND = { healthy: { label: 'Healthy', cls: 'good' }, watch: { label: 'Watch', cls: 'warn' }, at_risk: { label: 'At risk', cls: 'danger' } };

export default function HealthPage() {
  return <AppShell><HealthApp /></AppShell>;
}

function HealthApp() {
  const [data, setData] = useState<Board | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<string | null>(null);

  const load = async () => {
    try {
      setData(await rpc<Board>('projects', 'health_board'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const count = (band: Row['band']) => (data?.rows || []).filter((r) => r.band === band).length;

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Project health</h1>
          <p className="muted">Every active project scored out of 100, worst first. Open a row to see why.</p>
        </div>
      </div>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {!data ? (error ? null : <SkeletonTable rows={6} columns={5} />) : data.rows.length === 0 ? (
        <EmptyState icon="projects" title="No active projects" line="Health scores appear once a project is active." action={{ label: 'Go to projects', href: '/dashboard/projects' }} />
      ) : (
        <>
          <div className="stats">
            <div className="stat"><span className="stat-label">At risk</span><strong>{count('at_risk')}</strong></div>
            <div className="stat"><span className="stat-label">Watch</span><strong>{count('watch')}</strong></div>
            <div className="stat"><span className="stat-label">Healthy</span><strong>{count('healthy')}</strong></div>
          </div>
          <p className="muted">How the score works: {data.how}</p>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Project</th><th>Score</th><th>Late tasks</th><th>Forecast finish</th><th>End date</th><th>Hours</th><th aria-label="Why" /></tr></thead>
              <tbody>
                {data.rows.map((r) => (
                  <Fragment key={r.id}>
                    <tr>
                      <td><Link href={`/dashboard/projects/${r.id}`}>{r.number ? `${r.number} · ` : ''}{r.name}</Link></td>
                      <td><strong>{r.score}</strong> <span className={`badge ${BAND[r.band].cls}`}>{BAND[r.band].label}</span></td>
                      <td>{r.late_tasks} of {r.open_tasks}</td>
                      <td>{formatDate(r.plan_end)}{r.finish_chance != null && <span className="muted"> · {r.finish_chance}% on time</span>}</td>
                      <td>{formatDate(r.end_date)}</td>
                      <td>{Math.round(Number(r.hours))}{r.budget_hours ? ` / ${r.budget_hours}` : ''} h</td>
                      <td><button type="button" aria-expanded={open === r.id} onClick={() => setOpen(open === r.id ? null : r.id)}>Why?</button></td>
                    </tr>
                    {open === r.id && (
                      <tr key={`${r.id}-why`}>
                        <td colSpan={7}>
                          <ul>
                            {r.why.map((w, i) => <li key={i}>{w.points !== 0 && <strong>{w.points} </strong>}{w.text}</li>)}
                          </ul>
                          <Link href={`/dashboard/projects/schedule?project=${r.id}`}>Open the schedule</Link>
                          {' · '}
                          <Link href={`/dashboard/projects/baselines?project=${r.id}`}>Compare with baseline</Link>
                        </td>
                      </tr>
                    )}
                  </Fragment>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}
    </div>
  );
}
