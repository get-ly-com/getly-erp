import Link from 'next/link';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

export default function ResourceMatch() {
  return <AppShell><MatchApp /></AppShell>;
}

type Task = { id: string; title: string; project: string | null };
type Match = {
  task: { id: string; title: string; estimate: number | null; from: string; weeks: number };
  needs: { skill: string; min_level: number }[];
  people: { user_id: string; name: string; score: number; qualified: boolean; free_hours: number; rate: number | null; assigned: boolean; why: string }[];
};

const money = (n: number | null) => (n == null ? '—' : Number(n).toLocaleString(undefined, { maximumFractionDigits: 2 }));

// Pick a task; see who fits best, ranked by skills and free time, with the reason for each.
function MatchApp() {
  const [tasks, setTasks] = useState<Task[] | null>(null);
  const [task, setTask] = useState('');
  const [match, setMatch] = useState<Match | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(false);

  useEffect(() => {
    rpc<{ tasks: Task[] }>('projects', 'rp_skills_overview').then((d) => setTasks(d.tasks)).catch((err) => setError(err.message));
  }, []);
  useEffect(() => {
    if (!task) { setMatch(null); return; }
    setLoading(true);
    rpc<Match>('projects', 'rp_match', { p_task: task })
      .then((d) => { setMatch(d); setError(''); })
      .catch((err) => setError(err.message))
      .finally(() => setLoading(false));
  }, [task]);

  const best = match?.people.find((p) => p.qualified && !p.assigned);

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Find the right person</h1>
          <p className="muted">Choose a task to see who has the skills and the time. Score = skills met (up to 60), extra skill (up to 9) and free time in the task’s weeks (up to 30).</p>
        </div>
      </div>
      <ErrorNotice message={error} />
      {!tasks ? (error ? null : <SkeletonTable rows={3} columns={2} />) : tasks.length === 0 ? (
        <div className="card"><EmptyState icon="inbox" title="No open tasks" line="Add tasks to a project first." /></div>
      ) : (
        <div className="card">
          <label>Task
            <select value={task} onChange={(e) => setTask(e.target.value)}>
              <option value="">Choose a task…</option>
              {tasks.map((t) => <option key={t.id} value={t.id}>{t.title}{t.project ? ` (${t.project})` : ''}</option>)}
            </select>
          </label>
          <p className="muted small">Set what a task needs on <Link href="/dashboard/projects/resource-skills">Skills</Link>.</p>
        </div>
      )}

      {loading && <SkeletonTable rows={4} columns={4} />}
      {match && !loading && (
        <>
          <p aria-live="polite">
            <b>{match.task.title}</b>: {match.needs.length ? `needs ${match.needs.map((n) => `${n.skill} ${n.min_level}+`).join(', ')}` : 'no skills set, so anyone can do it'}
            {match.task.estimate ? `, about ${match.task.estimate}h` : ''}, weeks from {formatDate(match.task.from)}.
            {best ? <> Best fit: <b>{best.name}</b>.</> : ' No one who is not already on it meets every need.'}
          </p>
          {match.people.length === 0 ? <div className="card"><EmptyState compact icon="search" title="No people to compare" /></div> : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th scope="col">Person</th><th scope="col" className="num">Score</th><th scope="col">Fit</th><th scope="col" className="num">Free hours</th><th scope="col" className="num">Cost an hour</th><th scope="col">Why</th></tr></thead>
                <tbody>
                  {match.people.map((p) => (
                    <tr key={p.user_id}>
                      <td className="wrap"><strong>{p.name}</strong>{p.assigned && <span className="muted small"> (already on it)</span>}</td>
                      <td className="num">{p.score}</td>
                      <td>{p.qualified ? <span className="tag tag-green">Has the skills</span> : <span className="tag tag-red">Missing a skill</span>}</td>
                      <td className="num">{p.free_hours}</td>
                      <td className="num">{money(p.rate)}</td>
                      <td className="wrap muted small">{p.why}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
              <p className="muted small">Skills read as “skill their level / level needed”. Free hours are the working week less planned tasks and their usual unplanned work. Costs show for managers only.</p>
            </div>
          )}
        </>
      )}
    </div>
  );
}
