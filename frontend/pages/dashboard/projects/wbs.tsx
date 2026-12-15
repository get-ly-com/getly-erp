import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ProjectPlanPicker, { useProjectChoice } from '@/components/ProjectPlanPicker';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Work breakdown (migration 8290): tasks nest under other tasks, each line gets an outline number (1.2.3) and its
// hours, logged time, progress and dates roll up from everything below it.

type Row = {
  id: string; parent_id: string | null; title: string; depth: number; code: string; is_done: boolean;
  own_hours: number; hours: number; logged: number; tasks: number; done: number; pct: number | null;
  start_date: string | null; due_date: string | null; children: number;
};
type Tree = { rows: Row[]; can_edit: boolean };

export default function WbsPage() {
  return <AppShell><WbsApp /></AppShell>;
}

const hrs = (n: number) => `${Math.round(Number(n || 0) * 10) / 10} h`;

function WbsApp() {
  const { projects, projectId, choose, error: listError } = useProjectChoice();
  const [tree, setTree] = useState<Tree | null>(null);
  const [error, setError] = useState('');
  const [collapsed, setCollapsed] = useState<Set<string>>(new Set());
  const [moving, setMoving] = useState<Row | null>(null);
  const [parent, setParent] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    if (!projectId) return;
    try {
      setTree(await rpc<Tree>('projects', 'wbs_tree', { p_project: projectId }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { setTree(null); load(); }, [projectId]);

  const rows = tree?.rows || [];
  // hide rows under a collapsed line
  const hidden = new Set<string>();
  rows.forEach((row) => { if (row.parent_id && (collapsed.has(row.parent_id) || hidden.has(row.parent_id))) hidden.add(row.id); });
  const visible = rows.filter((row) => !hidden.has(row.id));

  // a line cannot move under itself or anything below it
  const below = (id: string) => {
    const out = new Set<string>([id]);
    rows.forEach((row) => { if (row.parent_id && out.has(row.parent_id)) out.add(row.id); });
    return out;
  };

  const toggle = (id: string) => setCollapsed((prev) => {
    const next = new Set(prev);
    if (next.has(id)) next.delete(id); else next.add(id);
    return next;
  });

  const saveParent = () => run(async () => {
    if (!moving) return;
    try {
      await rpc('projects', 'wbs_set_parent', { p_task: moving.id, p_parent: parent || null });
      toast.success(parent ? 'Task moved' : 'Task moved to top level', { detail: moving.title });
      setMoving(null);
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const top = rows.filter((row) => !row.parent_id);
  const total = top.reduce((sum, row) => ({ hours: sum.hours + Number(row.hours), logged: sum.logged + Number(row.logged), tasks: sum.tasks + row.tasks, done: sum.done + row.done }), { hours: 0, logged: 0, tasks: 0, done: 0 });

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Work breakdown</h1>
          <p className="muted">Break a project into parts and sub-parts. Hours, time logged, progress and dates add up from everything underneath.</p>
        </div>
        {projects && projects.length > 0 && <ProjectPlanPicker projects={projects} value={projectId} onChange={choose} />}
      </div>

      {(listError || error) && <ErrorNotice message={listError || error} onRetry={load} />}

      {projects && projects.length === 0 ? (
        <EmptyState icon="projects" title="No open projects" line="Start a project to break its work down here." action={{ label: 'Go to projects', href: '/dashboard/projects' }} />
      ) : !tree ? (
        <SkeletonTable rows={8} columns={6} />
      ) : rows.length === 0 ? (
        <EmptyState icon="projects" title="No tasks yet" line="Add tasks on the project's board, then arrange them here." action={{ label: 'Open the project', href: `/dashboard/projects/${projectId}` }} />
      ) : (
        <>
          <div className="stats">
            <div className="stat"><span className="stat-label">Tasks done</span><strong>{total.done} of {total.tasks}</strong></div>
            <div className="stat"><span className="stat-label">Hours estimated</span><strong>{hrs(total.hours)}</strong></div>
            <div className="stat"><span className="stat-label">Hours logged</span><strong>{hrs(total.logged)}</strong></div>
          </div>
          <div className="table-wrap">
            <table>
              <thead>
                <tr><th>No.</th><th>Work</th><th>Progress</th><th>Hours (logged / estimated)</th><th>Dates</th>{tree.can_edit && <th aria-label="Actions" />}</tr>
              </thead>
              <tbody>
                {visible.map((row) => (
                  <tr key={row.id}>
                    <td className="muted">{row.code}</td>
                    <td>
                      <span style={{ paddingLeft: (row.depth - 1) * 20, display: 'inline-flex', gap: 6, alignItems: 'center' }}>
                        {row.children > 0 ? (
                          <button type="button" className="link" onClick={() => toggle(row.id)} aria-expanded={!collapsed.has(row.id)}
                            aria-label={`${collapsed.has(row.id) ? 'Show' : 'Hide'} what is under ${row.title}`}>
                            {collapsed.has(row.id) ? '▸' : '▾'}
                          </button>
                        ) : <span aria-hidden style={{ width: 12 }} />}
                        <span style={{ fontWeight: row.children > 0 ? 600 : 400, textDecoration: row.is_done && row.children === 0 ? 'line-through' : undefined }}>{row.title}</span>
                        {row.children > 0 && <span className="muted">· {row.children} under it</span>}
                      </span>
                    </td>
                    <td>{row.pct === null ? '–' : `${row.pct}% (${row.done}/${row.tasks})`}</td>
                    <td>{hrs(row.logged)} / {hrs(row.hours)}{Number(row.logged) > Number(row.hours) && Number(row.hours) > 0 && <span className="badge warn" style={{ marginLeft: 6 }}>over</span>}</td>
                    <td className="muted">{row.start_date || row.due_date ? `${formatDate(row.start_date)} → ${formatDate(row.due_date)}` : '–'}</td>
                    {tree.can_edit && (
                      <td><button type="button" onClick={() => { setMoving(row); setParent(row.parent_id || ''); }}>Move</button></td>
                    )}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}

      {moving && (
        <div className="card" role="dialog" aria-label={`Move ${moving.title}`}>
          <h3>Move “{moving.title}”</h3>
          <label className="field">
            <span>Put it under</span>
            <select value={parent} onChange={(event) => setParent(event.target.value)}>
              <option value="">Top level</option>
              {rows.filter((row) => !below(moving.id).has(row.id)).map((row) => (
                <option key={row.id} value={row.id}>{row.code} {row.title}</option>
              ))}
            </select>
          </label>
          <div className="row-actions">
            <button type="button" className="primary" disabled={busy} onClick={saveParent}>{busy ? 'Saving…' : 'Save'}</button>
            <button type="button" onClick={() => setMoving(null)}>Cancel</button>
          </div>
        </div>
      )}
    </div>
  );
}
