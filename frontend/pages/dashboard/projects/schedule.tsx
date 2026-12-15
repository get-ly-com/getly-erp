import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ProjectPlanPicker, { useProjectChoice } from '@/components/ProjectPlanPicker';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Schedule (migrations 8291 + 8293): the critical path worked out from each task's "Waits on" list, optional
// best / likely / worst estimates (PERT) with a chance of finishing on time, and levelling suggestions for people
// booked over their working week. Every figure says how it was worked out.

type Task = {
  id: string; title: string; is_done: boolean; days: number; three_point: boolean; waits_on: string[];
  early_start: string; early_finish: string; late_start: string; late_finish: string; slack: number;
  critical: boolean; due_date: string | null; misses_due: boolean;
};
type Plan = { rows: Task[]; tasks: number; plan_end?: string; project_end?: string | null; days_late?: number | null; finish_chance?: number | null; why?: string; can_edit?: boolean };
type Load = { user_id: string; week: string; hours: number; capacity: number; overloaded: boolean };
type Move = { task_id: string; title: string; user_id: string; week: string; days: number; slack: number; why: string };
type Level = { load: Load[]; moves: Move[]; can_edit: boolean; how: string };
type Person = { user_id: string; name: string };

export default function SchedulePage() {
  return <AppShell><ScheduleApp /></AppShell>;
}

function ScheduleApp() {
  const { projects, projectId, choose, error: listError } = useProjectChoice();
  const [plan, setPlan] = useState<Plan | null>(null);
  const [level, setLevel] = useState<Level | null>(null);
  const [people, setPeople] = useState<Map<string, string>>(new Map());
  const [error, setError] = useState('');
  const [onlyCritical, setOnlyCritical] = useState(false);
  const [estimating, setEstimating] = useState<Task | null>(null);
  const [est, setEst] = useState({ best: '', likely: '', worst: '' });
  const { busy, run } = useSubmit();

  useEffect(() => {
    api.get('/api/projects/people').then((list: Person[]) => setPeople(new Map(list.map((p) => [p.user_id, p.name])))).catch(() => undefined);
  }, []);

  const load = async () => {
    if (!projectId) return;
    try {
      const [p, l] = await Promise.all([
        rpc<Plan>('projects', 'critical_path', { p_project: projectId }),
        rpc<Level>('projects', 'levelling', { p_project: projectId })
      ]);
      setPlan(p);
      setLevel(l);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { setPlan(null); setLevel(null); load(); }, [projectId]);

  const titles = new Map((plan?.rows || []).map((t) => [t.id, t.title]));
  const shown = (plan?.rows || []).filter((t) => !t.is_done && (!onlyCritical || t.critical));

  const saveEstimate = (clear = false) => run(async () => {
    if (!estimating) return;
    try {
      const n = (v: string) => (clear || v === '' ? null : Number(v));
      await rpc('projects', 'task_estimate_save', { p_task: estimating.id, p_best: n(est.best), p_likely: n(est.likely), p_worst: n(est.worst) });
      toast.success(clear ? 'Estimate cleared' : 'Estimate saved', { detail: estimating.title });
      setEstimating(null);
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const applyMove = (move: Move) => run(async () => {
    try {
      await rpc('projects', 'levelling_apply', { p_task: move.task_id, p_days: move.days });
      toast.success(`Moved ${move.days} days later`, { detail: move.title });
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const over = (level?.load || []).filter((l) => l.overloaded);

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Schedule</h1>
          <p className="muted">Which tasks decide the finish date, how much each one can slip, and who is booked for more than their week.</p>
        </div>
        {projects && projects.length > 0 && <ProjectPlanPicker projects={projects} value={projectId} onChange={choose} />}
      </div>

      {(listError || error) && <ErrorNotice message={listError || error} onRetry={load} />}

      {projects && projects.length === 0 ? (
        <EmptyState icon="projects" title="No open projects" line="Start a project to plan its schedule here." action={{ label: 'Go to projects', href: '/dashboard/projects' }} />
      ) : !plan ? (
        error ? null : <SkeletonTable rows={8} columns={6} />
      ) : plan.tasks === 0 ? (
        <EmptyState icon="projects" title="No tasks yet" line="Add tasks and set what each one waits on, then the schedule appears here." action={{ label: 'Open the project', href: `/dashboard/projects/${projectId}` }} />
      ) : (
        <>
          <div className="stats">
            <div className="stat"><span className="stat-label">Forecast finish</span><strong>{formatDate(plan.plan_end)}</strong></div>
            <div className="stat"><span className="stat-label">Project end date</span><strong>{plan.project_end ? formatDate(plan.project_end) : 'Not set'}</strong>
              {!!plan.days_late && <span className="badge danger">{plan.days_late} days late</span>}</div>
            <div className="stat"><span className="stat-label">Chance of finishing on time</span><strong>{plan.finish_chance == null ? '–' : `${plan.finish_chance}%`}</strong>
              {plan.finish_chance == null && <span className="muted">Add best / likely / worst days to critical tasks</span>}</div>
            <div className="stat"><span className="stat-label">Critical tasks</span><strong>{plan.rows.filter((t) => t.critical).length}</strong></div>
          </div>
          <details className="card">
            <summary>Why? How this is worked out</summary>
            <p className="muted">{plan.why} Slack is how many days a task can slip before the finish date moves. Tasks with no slack are critical.</p>
          </details>

          <div className="row-actions">
            <label><input type="checkbox" checked={onlyCritical} onChange={(event) => setOnlyCritical(event.target.checked)} /> Only critical tasks</label>
          </div>
          <div className="table-wrap">
            <table>
              <thead>
                <tr><th>Task</th><th>Days</th><th>Earliest</th><th>Latest start</th><th>Slack</th><th>Waits on</th>{plan.can_edit && <th aria-label="Actions" />}</tr>
              </thead>
              <tbody>
                {shown.map((t) => (
                  <tr key={t.id}>
                    <td>
                      {t.title}
                      {t.critical && <span className="badge danger" style={{ marginLeft: 6 }}>critical</span>}
                      {t.misses_due && <span className="badge warn" style={{ marginLeft: 6 }}>misses due {formatDate(t.due_date)}</span>}
                    </td>
                    <td>{t.days}{t.three_point && <span className="muted"> (3-point)</span>}</td>
                    <td>{formatDate(t.early_start)} → {formatDate(t.early_finish)}</td>
                    <td>{formatDate(t.late_start)}</td>
                    <td>{t.slack} {t.slack === 1 ? 'day' : 'days'}</td>
                    <td className="muted">{t.waits_on.length ? t.waits_on.map((id) => titles.get(id) || '…').join(', ') : '–'}</td>
                    {plan.can_edit && (
                      <td><button type="button" onClick={() => { setEstimating(t); setEst({ best: '', likely: '', worst: '' }); }}>Estimate</button></td>
                    )}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          {estimating && (
            <div className="card" role="dialog" aria-label={`Estimate ${estimating.title}`}>
              <h3>Three-point estimate: {estimating.title}</h3>
              <p className="muted">How many days if all goes well, most likely, and if things go wrong. The schedule uses (best + 4 × likely + worst) ÷ 6.</p>
              <div className="row-actions">
                {(['best', 'likely', 'worst'] as const).map((key) => (
                  <label key={key} className="field">
                    <span>{key === 'best' ? 'Best case days' : key === 'likely' ? 'Likely days' : 'Worst case days'}</span>
                    <input type="number" min="0.5" step="0.5" value={est[key]} onChange={(event) => setEst({ ...est, [key]: event.target.value })} />
                  </label>
                ))}
              </div>
              <div className="row-actions">
                <button type="button" className="primary" disabled={busy || !est.best || !est.likely || !est.worst} onClick={() => saveEstimate()}>Save</button>
                {estimating.three_point && <button type="button" disabled={busy} onClick={() => saveEstimate(true)}>Clear estimate</button>}
                <button type="button" onClick={() => setEstimating(null)}>Cancel</button>
              </div>
            </div>
          )}

          <h2>Levelling</h2>
          <p className="muted">{level?.how} Weeks over someone’s working week are listed with tasks that can move without changing the finish date.</p>
          {!level ? <SkeletonTable rows={3} columns={4} /> : over.length === 0 ? (
            <EmptyState tone="done" icon="check" compact title="Nobody is over-booked" line="Only tasks with estimated hours and people on them count." />
          ) : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Person</th><th>Week of</th><th>Booked</th><th>Available</th></tr></thead>
                <tbody>
                  {over.map((l) => (
                    <tr key={`${l.user_id}-${l.week}`}>
                      <td>{people.get(l.user_id) || 'Someone'}</td><td>{formatDate(l.week)}</td>
                      <td><strong>{l.hours} h</strong></td><td>{l.capacity} h</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          {level && level.moves.length > 0 && (
            <div className="stack">
              <h3>Suggested moves</h3>
              {level.moves.map((m) => (
                <div key={m.task_id} className="card">
                  <strong>Move “{m.title}” {m.days} {m.days === 1 ? 'day' : 'days'} later</strong>
                  <p className="muted">{people.get(m.user_id) || 'Someone'}, week of {formatDate(m.week)}. Why? {m.why}</p>
                  {level.can_edit && <button type="button" disabled={busy} onClick={() => applyMove(m)}>Move it</button>}
                </div>
              ))}
            </div>
          )}
          {level && over.length > 0 && level.moves.length === 0 && (
            <p className="muted">Every task in those weeks is critical, so moving it would push the finish date. Share the work or add people instead.</p>
          )}
        </>
      )}
    </div>
  );
}
