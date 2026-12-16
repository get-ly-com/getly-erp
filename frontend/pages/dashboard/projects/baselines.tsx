import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ProjectPlanPicker, { useProjectChoice } from '@/components/ProjectPlanPicker';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Baselines (migration 8292): save the agreed plan, then see what slipped, what was added or removed, and how far
// the forecast finish has moved since.

type Baseline = { id: string; name: string; note: string | null; created_at: string; is_primary: boolean; project_end: string | null; plan_end: string | null; tasks: number };
type Row = {
  id: string; title: string; state: 'kept' | 'added' | 'removed'; baseline_start: string | null; baseline_due: string | null;
  baseline_hours: number | null; start_date: string | null; due_date: string | null; hours: number | null;
  slip_days: number | null; hours_change: number | null;
};
type Summary = { slipped: number; earlier: number; added: number; removed: number; worst_slip: number; hours_then: number; hours_now: number; plan_end_now: string | null; end_moved_days: number | null };
type Compare = { baselines: Baseline[]; can_edit: boolean; baseline: { id: string; name: string; created_at: string; plan_end: string | null } | null; rows?: Row[]; summary?: Summary };

export default function BaselinesPage() {
  return <AppShell><BaselinesApp /></AppShell>;
}

const signed = (n: number) => (n > 0 ? `+${n}` : String(n));

function BaselinesApp() {
  const { projects, projectId, choose, error: listError } = useProjectChoice();
  const [data, setData] = useState<Compare | null>(null);
  const [picked, setPicked] = useState('');
  const [error, setError] = useState('');
  const [name, setName] = useState('');
  const [onlyChanged, setOnlyChanged] = useState(true);
  const { busy, run } = useSubmit();

  const load = async (baseline = picked) => {
    if (!projectId) return;
    try {
      setData(await rpc<Compare>('projects', 'baseline_compare', { p_project: projectId, p_baseline: baseline || null }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { setData(null); setPicked(''); load(''); }, [projectId]);

  const save = () => run(async () => {
    try {
      await rpc('projects', 'baseline_save', { p_project: projectId, p_name: name.trim() });
      toast.success('Baseline saved', { detail: name.trim() });
      setName('');
      setPicked('');
      await load('');
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const makeMain = (b: Baseline) => run(async () => {
    try {
      await rpc('projects', 'baseline_set_primary', { p_baseline: b.id });
      toast.success('Main baseline set', { detail: b.name });
      await load(picked);
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const remove = async (b: Baseline) => {
    if (!(await confirmDialog(`Delete baseline “${b.name}”? The live plan is not changed.`, { confirmLabel: 'Delete baseline' }))) return;
    run(async () => {
      try {
        await rpc('projects', 'baseline_delete', { p_baseline: b.id });
        toast.success('Baseline deleted', { detail: b.name });
        setPicked('');
        await load('');
      } catch (err: any) {
        toast.error(err.message);
      }
    });
  };

  const sum = data?.summary;
  const rows = (data?.rows || []).filter((r) => !onlyChanged || r.state !== 'kept' || (r.slip_days ?? 0) !== 0 || (r.hours_change ?? 0) !== 0);

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Baselines</h1>
          <p className="muted">Save the plan everyone agreed, then compare today’s plan with it: what slipped, what was added, and how far the finish moved.</p>
        </div>
        {projects && projects.length > 0 && <ProjectPlanPicker projects={projects} value={projectId} onChange={choose} />}
      </div>

      {(listError || error) && <ErrorNotice message={listError || error} onRetry={() => load()} />}

      {projects && projects.length === 0 ? (
        <EmptyState icon="projects" title="No open projects" line="Start a project to save its plan here." action={{ label: 'Go to projects', href: '/dashboard/projects' }} />
      ) : !data ? (
        error ? null : <SkeletonTable rows={6} columns={5} />
      ) : (
        <>
          {data.can_edit && (
            <form className="row-actions" onSubmit={(event) => { event.preventDefault(); if (name.trim()) save(); }}>
              <label className="field">
                <span>New baseline name</span>
                <input value={name} maxLength={120} placeholder="e.g. Signed-off plan" onChange={(event) => setName(event.target.value)} />
              </label>
              <button type="submit" className="primary" disabled={busy || !name.trim()}>{busy ? 'Saving…' : 'Save current plan'}</button>
            </form>
          )}

          {data.baselines.length === 0 ? (
            <EmptyState icon="projects" title="No baselines yet" line={data.can_edit ? 'Save the plan once it is agreed, so you can see later what changed.' : 'A manager can save the agreed plan here.'} />
          ) : (
            <>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Baseline</th><th>Saved</th><th>Forecast finish then</th><th>Tasks</th><th aria-label="Actions" /></tr></thead>
                  <tbody>
                    {data.baselines.map((b) => (
                      <tr key={b.id} className={data.baseline?.id === b.id ? 'selected' : ''}>
                        <td>{b.name}{b.is_primary && <span className="badge" style={{ marginLeft: 6 }}>main</span>}</td>
                        <td>{formatDate(b.created_at)}</td>
                        <td>{formatDate(b.plan_end)}</td>
                        <td>{b.tasks}</td>
                        <td className="row-actions">
                          <button type="button" disabled={data.baseline?.id === b.id} onClick={() => { setPicked(b.id); load(b.id); }}>Compare</button>
                          {data.can_edit && !b.is_primary && <button type="button" disabled={busy} onClick={() => makeMain(b)}>Make main</button>}
                          {data.can_edit && <button type="button" className="danger" disabled={busy} onClick={() => remove(b)}>Delete</button>}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>

              {data.baseline && sum && (
                <>
                  <h2>Today’s plan against “{data.baseline.name}”</h2>
                  <div className="stats">
                    <div className="stat"><span className="stat-label">Finish moved</span>
                      <strong>{sum.end_moved_days == null ? '–' : `${signed(sum.end_moved_days)} days`}</strong>
                      <span className="muted">{formatDate(data.baseline.plan_end)} → {formatDate(sum.plan_end_now)}</span></div>
                    <div className="stat"><span className="stat-label">Tasks slipped</span><strong>{sum.slipped}</strong>
                      {sum.worst_slip > 0 && <span className="muted">worst {sum.worst_slip} days</span>}</div>
                    <div className="stat"><span className="stat-label">Added / removed</span><strong>{sum.added} / {sum.removed}</strong></div>
                    <div className="stat"><span className="stat-label">Hours estimated</span><strong>{Math.round(sum.hours_then)} → {Math.round(sum.hours_now)}</strong></div>
                  </div>
                  <label><input type="checkbox" checked={onlyChanged} onChange={(event) => setOnlyChanged(event.target.checked)} /> Only tasks that changed</label>
                  {rows.length === 0 ? (
                    <EmptyState tone="done" icon="check" compact title="Nothing has changed" line="Every task is on its baseline dates and hours." />
                  ) : (
                    <div className="table-wrap">
                      <table>
                        <thead><tr><th>Task</th><th>Due then</th><th>Due now</th><th>Slip</th><th>Hours then → now</th></tr></thead>
                        <tbody>
                          {rows.map((r) => (
                            <tr key={r.id}>
                              <td>{r.title}{r.state !== 'kept' && <span className={`badge ${r.state === 'added' ? '' : 'warn'}`} style={{ marginLeft: 6 }}>{r.state}</span>}</td>
                              <td>{formatDate(r.baseline_due)}</td>
                              <td>{formatDate(r.due_date)}</td>
                              <td>{r.slip_days == null ? '–' : <span className={r.slip_days > 0 ? 'late' : ''}>{signed(r.slip_days)} days</span>}</td>
                              <td>{r.baseline_hours ?? '–'} → {r.hours ?? '–'}</td>
                            </tr>
                          ))}
                        </tbody>
                      </table>
                    </div>
                  )}
                </>
              )}
            </>
          )}
        </>
      )}
    </div>
  );
}
