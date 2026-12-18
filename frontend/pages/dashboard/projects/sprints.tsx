import { useRouter } from 'next/router';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ProjectsNav from '@/components/ProjectsNav';
import SprintBurndown from '@/components/SprintBurndown';
import SprintPlanner from '@/components/SprintPlanner';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { BarChart } from '@/components/ui/DataViz';
import { api, formatDate, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

export default function SprintsPage() {
  return <AppShell><Sprints /></AppShell>;
}

const addDays = (iso: string, n: number) => {
  const d = new Date(`${iso}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
};

function Sprints() {
  const router = useRouter();
  const projectId = typeof router.query.project === 'string' ? router.query.project : '';
  const [projects, setProjects] = useState<any[] | null>(null);
  const [board, setBoard] = useState<any>(null);
  const [insights, setInsights] = useState<any>(null);
  const [burn, setBurn] = useState<any>(null);
  const [pick, setPick] = useState('');
  const [error, setError] = useState('');
  const [form, setForm] = useState({ name: '', start_date: today(), end_date: addDays(today(), 13), goal: '' });
  const { busy, run } = useSubmit();

  useEffect(() => { api.get('/api/projects').then((list) => setProjects(Array.isArray(list) ? list : [])).catch((e) => setError(e.message)); }, []);

  const load = useCallback(() => {
    if (!projectId) return;
    setError('');
    Promise.all([api.get(`/api/projects/sprint-board/${projectId}`), api.get(`/api/projects/sprint-insights/${projectId}`)])
      .then(([b, i]) => { setBoard(b); setInsights(i); })
      .catch((e) => setError(e.message));
  }, [projectId]);
  useEffect(() => { setBoard(null); load(); }, [load]);

  const sprints: any[] = board?.sprints || [];
  const open = sprints.filter((x) => x.status !== 'completed');
  const current = sprints.find((x) => x.id === pick) || sprints.find((x) => x.status === 'active') || open[0] || null;

  useEffect(() => {
    if (!current) { setBurn(null); return; }
    api.get(`/api/projects/sprints/${current.id}/burndown`).then(setBurn).catch(() => setBurn(null));
  }, [current?.id, board]);

  const act = (task: () => Promise<any>, done: string) => run(async () => {
    try { await task(); toast.success(done); load(); } catch (err: any) { toast.error(err.message || 'That did not work'); }
  });
  const create = (e: React.FormEvent) => {
    e.preventDefault();
    act(async () => {
      const made = await api.post('/api/projects/sprints', { project_id: projectId, ...form, goal: form.goal || null });
      setPick(made.id); setForm({ ...form, name: '', goal: '' });
    }, 'Sprint created');
  };
  const complete = () => {
    const next = open.find((x) => x.id !== current.id && x.status === 'planned');
    const unfinished = current.task_count - current.done_count;
    const where = next ? `move to "${next.name}"` : 'go back to the backlog';
    if (!window.confirm(`Complete "${current.name}"? ${unfinished} unfinished task${unfinished === 1 ? '' : 's'} will ${where}.`)) return;
    act(() => api.post(`/api/projects/sprints/${current.id}/complete`, { next_sprint_id: next?.id ?? null }), 'Sprint completed');
  };

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div><h1>Sprints</h1><p className="muted">Plan a few weeks of work, track it with story points, and see how fast the team really goes.</p></div>
      </div>
      <ErrorNotice message={error} onRetry={load} />
      <label>Project
        <select value={projectId} onChange={(e) => router.replace({ query: e.target.value ? { project: e.target.value } : {} })}>
          <option value="">Choose a project</option>
          {(projects || []).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
        </select>
      </label>

      {!projectId ? (projects ? <div className="card"><EmptyState icon="search" title="Choose a project" line="Sprints belong to one project." /></div> : <SkeletonTable rows={3} columns={3} />)
        : !board ? (error ? null : <SkeletonTable rows={5} columns={4} />) : (
        <>
          <form className="card" onSubmit={create} style={{ display: 'flex', flexWrap: 'wrap', gap: 8, alignItems: 'end', padding: 12 }}>
            <label>Sprint name<input required maxLength={120} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} placeholder="Sprint 1" /></label>
            <label>Starts<input type="date" required value={form.start_date} onChange={(e) => setForm({ ...form, start_date: e.target.value })} /></label>
            <label>Ends<input type="date" required value={form.end_date} onChange={(e) => setForm({ ...form, end_date: e.target.value })} /></label>
            <label style={{ flex: '1 1 200px' }}>Goal<input maxLength={1000} value={form.goal} onChange={(e) => setForm({ ...form, goal: e.target.value })} placeholder="What should be true at the end?" /></label>
            <button type="submit" disabled={busy}>Add sprint</button>
          </form>

          {sprints.length === 0 ? (
            <div className="card"><EmptyState icon="inbox" title="No sprints yet" line="Add your first sprint above, then pull tasks into it from the backlog." /></div>
          ) : (
            <>
              <div role="tablist" aria-label="Sprints" style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                {sprints.map((x) => (
                  <button key={x.id} type="button" role="tab" aria-selected={current?.id === x.id} className={current?.id === x.id ? '' : 'ghost always'}
                    onClick={() => setPick(x.id)}>{x.name} · {x.status === 'active' ? 'running' : x.status}</button>
                ))}
              </div>
              {current && (
                <>
                  <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
                    <strong>{current.name}</strong><span className="muted">{formatDate(current.start_date)} to {formatDate(current.end_date)}</span>
                    {current.status === 'planned' && <button type="button" disabled={busy} onClick={() => act(() => api.post(`/api/projects/sprints/${current.id}/start`, {}), 'Sprint started')}>Start sprint</button>}
                    {current.status === 'active' && <button type="button" disabled={busy} onClick={complete}>Complete sprint</button>}
                    {current.status === 'planned' && <button type="button" className="ghost always" disabled={busy}
                      onClick={() => window.confirm(`Delete "${current.name}"? Its tasks go back to the backlog.`) && act(() => api.delete(`/api/projects/sprints/${current.id}`), 'Sprint deleted')}>Delete</button>}
                  </div>
                  <SprintPlanner sprint={current} tasks={board.tasks} suggested={insights?.suggested_points ?? null} reason={insights?.reason || ''}
                    onChange={load} onOpenTask={(id) => router.push(`/dashboard/projects/${projectId}?task=${id}`)} />
                  {burn && <div className="card" style={{ padding: 12 }}><h3 style={{ marginTop: 0 }}>Burndown</h3><SprintBurndown days={burn.days} scope={burn.scope} /></div>}
                </>
              )}
            </>
          )}
          {insights && insights.velocity.length > 0 && (
            <div className="card" style={{ padding: 12 }}>
              <h3 style={{ marginTop: 0 }}>Velocity</h3>
              <BarChart label="Points finished in each completed sprint" fmt={(n) => `${n} pts`}
                rows={insights.velocity.map((v: any) => ({ key: v.id, label: v.name, value: Number(v.completed) || 0,
                  detail: `${v.committed} planned · cost ${Math.round(v.cost)}` }))}
                summary={`Average ${insights.average_velocity} points per sprint`} />
            </div>
          )}
        </>
      )}
    </div>
  );
}
