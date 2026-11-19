import Link from 'next/link';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { PriorityFlag } from '@/components/ProjectForms';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { api, formatDate, today } from '@/lib/api';

export default function MyTasks() {
  return <AppShell><MyTasksApp /></AppShell>;
}

// Every open task you are on, across all projects, soonest first
function MyTasksApp() {
  const [tasks, setTasks] = useState<any[] | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    api.get('/api/projects/my-tasks').then(setTasks).catch((err) => setError(err.message));
  }, []);

  const now = today();
  const sorted = (tasks || []).slice().sort((a, b) => (a.due_date || '9999').localeCompare(b.due_date || '9999'));

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>My tasks</h1>
          <p className="muted">Open tasks you are on, across every project.</p>
        </div>
      </div>
      <ErrorNotice message={error} />
      {!tasks ? (error ? null : <SkeletonTable rows={4} columns={5} />) : sorted.length === 0 ? (
        <div className="card">
          <EmptyState tone="done" icon="inbox" title="No tasks on your plate" line="Tasks show up here when someone puts you on them in a project."
            action={{ label: 'See projects', href: '/saas/projects' }} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Task</th><th>Project</th><th>Stage</th><th>Priority</th><th>Due</th></tr></thead>
            <tbody>
              {sorted.map((task) => (
                <tr key={task.id}>
                  <td className="wrap"><strong>{task.title}</strong></td>
                  <td className="wrap"><Link href={`/saas/projects/${task.project_id}`}>{task.project_number} {task.project_name}</Link></td>
                  <td>{task.stage_name}</td>
                  <td><PriorityFlag priority={task.priority} showNormal /></td>
                  <td>{task.due_date ? <span className={task.due_date < now ? 'badge overdue' : ''}>{formatDate(task.due_date)}</span> : <span className="muted">—</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
