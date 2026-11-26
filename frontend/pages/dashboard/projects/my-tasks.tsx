import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { PriorityFlag } from '@/components/ProjectForms';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { api, formatDate, today } from '@/lib/api';
import s from '@/styles/projects.module.css';

export default function MyTasks() {
  return <AppShell><MyTasksApp /></AppShell>;
}

type Show = 'all' | 'overdue' | 'week' | 'undated';
const FILTERS: { key: Show; label: string }[] = [
  { key: 'all', label: 'All' },
  { key: 'overdue', label: 'Overdue' },
  { key: 'week', label: 'Due this week' },
  { key: 'undated', label: 'No date' }
];
const plusDays = (iso: string, days: number) => {
  const d = new Date(`${iso}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + days);
  return d.toISOString().slice(0, 10);
};

// Every open task you are on, across all projects, soonest first
function MyTasksApp() {
  const router = useRouter();
  const [tasks, setTasks] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [show, setShowState] = useState<Show>('all');
  const [search, setSearch] = useState('');

  const load = () => {
    setError('');
    api.get('/api/projects/my-tasks').then(setTasks).catch((err) => setError(err.message));
  };
  useEffect(load, []);

  useEffect(() => {
    const wanted = router.query.show;
    if (typeof wanted === 'string' && FILTERS.some((f) => f.key === wanted)) setShowState(wanted as Show);
  }, [router.query.show]);
  const setShow = (next: Show) => {
    setShowState(next);
    router.replace({ pathname: router.pathname, query: next === 'all' ? {} : { show: next } }, undefined, { shallow: true });
  };

  const now = today();
  const weekEnd = plusDays(now, 7);
  const sorted = useMemo(() => (tasks || []).slice().sort((a, b) => (a.due_date || '9999').localeCompare(b.due_date || '9999')), [tasks]);
  const test: Record<Show, (task: any) => boolean> = {
    all: () => true,
    overdue: (task) => !!task.due_date && task.due_date < now,
    week: (task) => !!task.due_date && task.due_date >= now && task.due_date <= weekEnd,
    undated: (task) => !task.due_date
  };
  const counts = Object.fromEntries(FILTERS.map((f) => [f.key, sorted.filter(test[f.key]).length])) as Record<Show, number>;
  const words = search.trim().toLowerCase();
  const shown = sorted.filter(test[show]).filter((task) => !words || `${task.title} ${task.project_number} ${task.project_name} ${task.stage_name}`.toLowerCase().includes(words));
  const clear = () => { setShow('all'); setSearch(''); };

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>My tasks</h1>
          <p className="muted">Open tasks you are on, across every project.</p>
        </div>
      </div>
      <ErrorNotice message={error} onRetry={load} />

      {tasks && sorted.length > 0 && (
        <p className={s.headline} aria-live="polite">
          {sorted.length} open task{sorted.length === 1 ? '' : 's'}: {counts.overdue} overdue, {counts.week} due in the next 7 days.
        </p>
      )}
      {tasks && counts.overdue > 0 && show !== 'overdue' && (
        <div className={`${s.callout} ${s.calloutDanger}`} role="status">
          <span><b>{counts.overdue} task{counts.overdue === 1 ? ' is' : 's are'} overdue.</b> Oldest was due {formatDate(sorted.find(test.overdue)?.due_date)}.</span>
          <button type="button" className="small always" onClick={() => setShow('overdue')}>Show overdue</button>
        </div>
      )}

      {tasks && sorted.length > 0 && (
        <div className={s.toolbar}>
          <input type="search" aria-label="Search my tasks" placeholder="Search by task, project or stage" value={search} onChange={(e) => setSearch(e.target.value)} />
          <Segmented label="Show tasks" value={show} onChange={setShow}
            options={FILTERS.map((f) => ({ value: f.key, label: `${f.label} ${counts[f.key]}` }))} />
          {(show !== 'all' || search) && <button type="button" className="small ghost always" onClick={clear}>Clear filters</button>}
          <span className={s.toolbarEnd} aria-live="polite">{shown.length} of {sorted.length} tasks</span>
        </div>
      )}

      {!tasks ? (error ? null : <SkeletonTable rows={4} columns={5} />) : sorted.length === 0 ? (
        <div className="card">
          <EmptyState tone="done" icon="inbox" title="No tasks on your plate" line="Tasks show up here when someone puts you on them in a project."
            action={{ label: 'See projects', href: '/dashboard/projects' }} />
        </div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="Nothing matches" line="Try another word or another filter." action={{ label: 'Clear filters', onClick: clear }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <caption className="sr-only">My open tasks, soonest due first</caption>
            <thead><tr><th scope="col">Task</th><th scope="col">Project</th><th scope="col" className={s.hideSm}>Stage</th><th scope="col" className={s.hideSm}>Priority</th><th scope="col">Due</th></tr></thead>
            <tbody>
              {shown.map((task) => {
                const late = test.overdue(task);
                return (
                  <tr key={task.id}>
                    <td className="wrap"><strong>{task.title}</strong></td>
                    <td className="wrap"><Link href={`/dashboard/projects/${task.project_id}`}>{task.project_number} {task.project_name}</Link></td>
                    <td className={s.hideSm}>{task.stage_name}</td>
                    <td className={s.hideSm}><PriorityFlag priority={task.priority} showNormal /></td>
                    <td>{task.due_date ? <span className={late ? 'badge overdue' : ''}>{formatDate(task.due_date)}{late ? ' · overdue' : ''}</span> : <span className="muted">No date</span>}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
