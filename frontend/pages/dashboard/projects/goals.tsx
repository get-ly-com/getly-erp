import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ProjectGoalCard from '@/components/ProjectGoalCard';
import ProjectGoalsWidget from '@/components/ProjectGoalsWidget';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

export default function GoalsPage() {
  return <AppShell><Goals /></AppShell>;
}

const TYPES = [['number', 'A number'], ['percent', 'A percent'], ['yes_no', 'Yes or no'], ['tasks_done', 'Tasks done in a project']];

function Goals() {
  const [goals, setGoals] = useState<any[] | null>(null);
  const [projects, setProjects] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [form, setForm] = useState({ name: '', due_date: '', target_type: 'number', target_value: '100', project_id: '' });
  const { busy, run } = useSubmit();
  const load = useCallback(() => {
    setError('');
    api.get('/api/projects/goals').then(setGoals).catch((e) => setError(e.message));
  }, []);
  useEffect(() => { load(); api.get('/api/projects').then((l) => setProjects(Array.isArray(l) ? l : [])).catch(() => undefined); }, [load]);
  const create = (e: React.FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await api.post('/api/projects/goals', { name: form.name, due_date: form.due_date || null, target_type: form.target_type,
          target_value: Number(form.target_value), project_id: form.project_id || null });
        setForm({ ...form, name: '' }); toast.success('Goal created'); load();
      } catch (err: any) { toast.error(err.message || 'Could not create the goal'); }
    });
  };
  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head"><div><h1>Goals</h1><p className="muted">Set a goal, add key results, and watch progress roll up. Some key results read real company numbers.</p></div></div>
      <ErrorNotice message={error} onRetry={load} />
      {goals && goals.length > 0 && <ProjectGoalsWidget />}
      <form className="card" onSubmit={create} style={{ display: 'flex', flexWrap: 'wrap', gap: 8, alignItems: 'end', padding: 12 }}>
        <label style={{ flex: '1 1 220px' }}>Goal<input required maxLength={200} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} placeholder="Launch the new service" /></label>
        <label>Due<input type="date" value={form.due_date} onChange={(e) => setForm({ ...form, due_date: e.target.value })} /></label>
        <label>Measured as<select value={form.target_type} onChange={(e) => setForm({ ...form, target_type: e.target.value })}>{TYPES.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></label>
        {(form.target_type === 'number' || form.target_type === 'percent') && <label>Target<input type="number" step="any" value={form.target_value} onChange={(e) => setForm({ ...form, target_value: e.target.value })} /></label>}
        {form.target_type === 'tasks_done' && <label>Project<select required value={form.project_id} onChange={(e) => setForm({ ...form, project_id: e.target.value })}><option value="">Choose</option>{projects.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>}
        <button type="submit" disabled={busy}>Add goal</button>
      </form>
      {!goals ? (error ? null : <SkeletonTable rows={4} columns={3} />) : goals.length === 0 ? (
        <div className="card"><EmptyState icon="inbox" title="No goals yet" line="Add a goal above. Then add key results that measure it." /></div>
      ) : goals.map((g) => <ProjectGoalCard key={g.id} goal={g} projects={projects} onChange={load} />)}
    </div>
  );
}
