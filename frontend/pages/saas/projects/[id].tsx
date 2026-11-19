import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { Avatar, Avatars, BILLING_LABELS, BudgetMeter, Health, PRIORITY_LABELS, PriorityFlag, ProjectForm, ProjectStatus, TimeStatus, stageTone } from '@/components/ProjectForms';
import ProjectsNav from '@/components/ProjectsNav';
import ProjectTimeline from '@/components/ProjectTimeline';
import { SkeletonStats, SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money, queryId, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/projects.module.css';

export default function ProjectPage() {
  return <AppShell><ProjectApp /></AppShell>;
}

function ProjectApp() {
  const router = useRouter();
  const projectId = queryId(router.query.id);
  const canEdit = useAccount()?.canEdit;
  const [detail, setDetail] = useState<any>(null);
  const [people, setPeople] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [view, setView] = useState<'board' | 'list' | 'timeline' | 'billing'>('board');
  const [editing, setEditing] = useState(false);
  const [openTask, setOpenTask] = useState<string | null>(null);

  const load = async () => {
    if (!projectId) return;
    try {
      setDetail(await api.get(`/api/projects/${projectId}`));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
    api.get('/api/projects/people').then(setPeople).catch(() => setPeople([]));
  }, [projectId]);

  if (!detail) {
    return (
      <div className="stack">
        <ProjectsNav />
        {error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonStats count={4} />}
      </div>
    );
  }

  const { project, stages, tasks } = detail;
  const stats = project.stats || {};
  const editable = canEdit && detail.can_edit && project.status !== 'cancelled';
  const names = new Map<string, string>(people.map((row) => [row.user_id, row.name]));
  const sortedStages = stages.slice().sort((a: any, b: any) => a.position - b.position);
  const perStage = sortedStages.map((stage: any, index: number) => ({
    stage, tone: stageTone(stage, index, sortedStages.length), count: tasks.filter((task: any) => task.stage_id === stage.id).length
  }));
  const rate = project.billing_type === 'time_materials' && project.hourly_rate ? `${money(project.hourly_rate)} an hour`
    : project.billing_type === 'fixed' && project.fixed_price ? `Fixed ${money(project.fixed_price)}` : BILLING_LABELS[project.billing_type];

  return (
    <div className="stack">
      <ProjectsNav />
      <header className={s.hero}>
        <div className={s.heroTop}>
          <div style={{ minWidth: 0 }}>
            <div className={s.crumbs}><Link href="/saas/projects">Projects</Link><Icon name="chevron-right" size={12} /><span>{project.number}</span></div>
            <h1 className={s.heroTitle}>{project.name}</h1>
            <div className={s.facts}>
              <span><Icon name="company" size={14} /><strong>{project.customer_name || 'No customer'}</strong></span>
              <span><Icon name="money" size={14} />{rate}</span>
              {(project.start_date || project.end_date) && <span><Icon name="scheduler" size={14} />{formatDate(project.start_date)} → {formatDate(project.end_date)}</span>}
              {project.manager_name && <span><Avatar name={project.manager_name} size={18} />Led by {project.manager_name}</span>}
            </div>
          </div>
          <div className={s.heroActions}>
            <ProjectStatus status={project.status} />
            <Health stats={stats} />
            {canEdit && detail.can_lead && <button onClick={() => setEditing(true)}><Icon name="settings" size={15} /> Edit</button>}
          </div>
        </div>
        {project.description && <p className="muted" style={{ margin: 0, maxWidth: '72ch' }}>{project.description}</p>}
      </header>

      <div className={s.tiles}>
        <div className={s.tile}>
          <span className={s.tileLabel}>Progress</span>
          <span className={s.tileValue}>{Math.round(Number(stats.progress || 0))}%</span>
          {tasks.length > 0 && (
            <>
              <div className={s.split} aria-hidden="true">
                {perStage.filter((row: any) => row.count).map((row: any) => <span key={row.stage.id} style={{ flexGrow: row.count, background: row.tone }} />)}
              </div>
              <div className={s.legend}>
                {perStage.map((row: any) => <span key={row.stage.id}><i style={{ background: row.tone }} />{row.stage.name} {row.count}</span>)}
              </div>
            </>
          )}
        </div>
        <div className={s.tile}>
          <span className={s.tileLabel}>Hours</span>
          <span className={s.tileValue}>{Number(stats.hours || 0)}<span className="muted" style={{ fontSize: 'var(--text-md)', fontWeight: 500 }}>{project.budget_hours ? ` of ${Number(project.budget_hours)}` : ' logged'}</span></span>
          {project.budget_hours ? <BudgetMeter used={stats.hours} budget={project.budget_hours} /> : <span className={s.tileNote}>{Number(stats.estimated_hours || 0)} hours estimated on tasks</span>}
        </div>
        <div className={`${s.tile} ${stats.tasks_overdue ? s.tileBad : ''}`}>
          <span className={s.tileLabel}>Overdue tasks</span>
          <span className={s.tileValue}>{stats.tasks_overdue || 0}</span>
          <span className={s.tileNote}>{(stats.health_reasons || []).join('. ') || 'Everything is on schedule'}</span>
        </div>
        <button type="button" className={s.tile} onClick={() => setView('billing')} style={{ font: 'inherit', cursor: 'pointer', textAlign: 'left' }}>
          <span className={s.tileLabel}>Ready to bill</span>
          <span className={s.tileValue}>{money(stats.unbilled)}</span>
          <span className={s.tileNote}>{money(stats.invoiced)} invoiced · {Number(stats.hours_waiting || 0)} h waiting</span>
        </button>
      </div>

      <div className={s.toolbar}>
        <div className={s.segmented} role="group" aria-label="View">
          <button type="button" aria-pressed={view === 'board'} onClick={() => setView('board')}><Icon name="projects" size={14} /> Board</button>
          <button type="button" aria-pressed={view === 'list'} onClick={() => setView('list')}><Icon name="menu" size={14} /> List</button>
          <button type="button" aria-pressed={view === 'timeline'} onClick={() => setView('timeline')}><Icon name="scheduler" size={14} /> Timeline</button>
          <button type="button" aria-pressed={view === 'billing'} onClick={() => setView('billing')}><Icon name="invoice" size={14} /> Time and billing</button>
        </div>
        <span className={s.toolbarEnd} aria-live="polite">{stats.tasks_done || 0} of {stats.tasks_total || 0} tasks done</span>
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {view === 'billing' ? (
        <Billing detail={detail} onChanged={load} />
      ) : view === 'timeline' ? (
        <ProjectTimeline stages={sortedStages} tasks={tasks} milestones={detail.milestones || []} editable={!!editable} names={names} onOpen={setOpenTask} onChanged={load} />
      ) : (
        <Board stages={sortedStages} tasks={tasks} projectId={project.id} editable={!!editable} names={names} list={view === 'list'} onChanged={load} onOpen={setOpenTask} />
      )}

      {editing && <ProjectForm project={project} onClose={() => setEditing(false)} onSaved={load} />}
      <TaskDrawer taskId={openTask} stages={sortedStages} people={people} editable={!!editable} onClose={() => setOpenTask(null)} onChanged={load} />
    </div>
  );
}

function TaskMeta({ task, names }: { task: any; names: Map<string, string> }) {
  const now = today();
  const late = !task.is_done && task.due_date && task.due_date < now;
  const checklist: any[] = task.checklist || [];
  return (
    <>
      <PriorityFlag priority={task.priority} />
      {task.due_date && <span className={late ? s.late : ''}><Icon name="scheduler" size={12} />{late ? 'Late · ' : ''}{formatDate(task.due_date)}</span>}
      {(task.estimated_hours || task.logged_hours) ? <span><Icon name="clock" size={12} />{Number(task.logged_hours || 0)}/{Number(task.estimated_hours || 0)} h</span> : null}
      {checklist.length > 0 && <span><Icon name="check" size={12} />{checklist.filter((item) => item.done).length} of {checklist.length}</span>}
      {task.comment_count > 0 && <span><Icon name="chat" size={12} />{task.comment_count}</span>}
      {(task.assignees || []).length > 0 && <Avatars names={task.assignees.map((id: string) => names.get(id) || 'Someone')} size={20} />}
    </>
  );
}

function Board({ stages, tasks, projectId, editable, names, list, onChanged, onOpen }: {
  stages: any[]; tasks: any[]; projectId: string; editable: boolean; names: Map<string, string>; list: boolean;
  onChanged: () => Promise<void>; onOpen: (id: string) => void;
}) {
  const { busy, run } = useSubmit();
  const [drafts, setDrafts] = useState<Record<string, string>>({});
  const [adding, setAdding] = useState<string | null>(null);

  const move = (task: any, stageId: string) => run(async () => {
    try {
      await api.post(`/api/projects/tasks/${task.id}/move`, { stage_id: stageId, index: 0 });
      await onChanged();
      const stage = stages.find((row) => row.id === stageId);
      toast.success(stage?.is_done ? 'Task done' : 'Task moved', { detail: `${task.title} → ${stage?.name}` });
    } catch (err: any) {
      toast.error('Could not move the task', { detail: err.message });
    }
  });

  const add = (event: FormEvent, stageId: string) => {
    event.preventDefault();
    const title = (drafts[stageId] || '').trim();
    if (!title) return;
    return run(async () => {
      try {
        await api.post('/api/projects/tasks', { project_id: projectId, stage_id: stageId, title });
        setDrafts((current) => ({ ...current, [stageId]: '' }));
        await onChanged();
      } catch (err: any) {
        toast.error('Could not add the task', { detail: err.message });
      }
    });
  };

  const addForm = (stage: any) => (adding === stage.id ? (
    <form className={s.addRow} onSubmit={(event) => add(event, stage.id)}>
      <input autoFocus aria-label={`New task in ${stage.name}`} placeholder="What needs doing?" maxLength={300} value={drafts[stage.id] || ''}
        onChange={(e) => setDrafts((current) => ({ ...current, [stage.id]: e.target.value }))}
        onKeyDown={(e) => { if (e.key === 'Escape') setAdding(null); }} />
      <button className="primary" disabled={busy || !(drafts[stage.id] || '').trim()}>Add</button>
    </form>
  ) : (
    <button type="button" className={s.addGhost} onClick={() => setAdding(stage.id)}><Icon name="plus" size={14} /> Add task</button>
  ));

  const stageSelect = (task: any) => editable && (
    <select aria-label={`Stage for ${task.title}`} value={task.stage_id} disabled={busy} onClick={(e) => e.stopPropagation()}
      onChange={(e) => move(task, e.target.value)}>
      {stages.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
    </select>
  );

  if (list) {
    return (
      <div className="stack">
        {stages.map((stage, index) => {
          const items = tasks.filter((task) => task.stage_id === stage.id).sort((a, b) => a.position - b.position);
          return (
            <section key={stage.id} className={`card ${s.group}`} style={{ padding: 0, ['--tone' as any]: stageTone(stage, index, stages.length) }} aria-label={stage.name}>
              <div className={s.groupHead}><span className={s.stagePill}>{stage.name}</span><span className={s.count}>{items.length}</span></div>
              {items.map((task) => (
                <div key={task.id} className={s.row} onClick={() => onOpen(task.id)}>
                  <div style={{ display: 'grid', gap: 4, minWidth: 0 }}>
                    <button type="button" className={s.rowTitle} onClick={(e) => { e.stopPropagation(); onOpen(task.id); }}>{task.title}</button>
                    <div className={s.cardMeta}><TaskMeta task={task} names={names} /></div>
                  </div>
                  <div className={s.cardFoot}>{stageSelect(task)}</div>
                </div>
              ))}
              {editable && <div style={{ padding: '6px 10px' }}>{addForm(stage)}</div>}
            </section>
          );
        })}
      </div>
    );
  }

  return (
    <div className={s.board}>
      {stages.map((stage, index) => {
        const items = tasks.filter((task) => task.stage_id === stage.id).sort((a, b) => a.position - b.position);
        return (
          <section key={stage.id} className={s.column} style={{ ['--tone' as any]: stageTone(stage, index, stages.length) }} aria-label={stage.name}>
            <div className={s.columnHead}>
              <span style={{ display: 'flex', alignItems: 'center', gap: 8 }}><span className={s.stagePill}>{stage.name}</span><span className={s.count}>{items.length}</span></span>
              {editable && <button type="button" className={s.iconButton} aria-label={`Add task to ${stage.name}`} onClick={() => setAdding(stage.id)}><Icon name="plus" size={16} /></button>}
            </div>
            {items.length === 0 && adding !== stage.id && <div className={s.empty}>Nothing here yet</div>}
            {items.map((task) => {
              const late = !task.is_done && task.due_date && task.due_date < today();
              return (
                <article key={task.id} className={`${s.card} ${late ? s.isLate : ''} ${task.is_done ? s.isDone : ''}`}>
                  <button type="button" className={s.cardTitle} onClick={() => onOpen(task.id)}>{task.title}</button>
                  <div className={s.cardMeta}><TaskMeta task={task} names={names} /></div>
                  {editable && <div className={s.cardFoot}><span className={s.count} style={{ fontSize: 'var(--text-xs)' }}>Move to</span>{stageSelect(task)}</div>}
                </article>
              );
            })}
            {editable && addForm(stage)}
          </section>
        );
      })}
    </div>
  );
}

function TaskDrawer({ taskId, stages, people, editable, onClose, onChanged }: {
  taskId: string | null; stages: any[]; people: any[]; editable: boolean; onClose: () => void; onChanged: () => Promise<void>;
}) {
  const [task, setTask] = useState<any>(null);
  const [form, setForm] = useState<any>(null);
  const [comment, setComment] = useState('');
  const [time, setTime] = useState({ hours: '', entry_date: today(), note: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async (id: string) => {
    try {
      const row = await api.get(`/api/projects/tasks/${id}`);
      setTask(row);
      setForm({
        title: row.title || '',
        description: row.description || '',
        stage_id: row.stage_id,
        priority: row.priority || 'normal',
        due_date: row.due_date || '',
        estimated_hours: row.estimated_hours ?? '',
        assignees: row.assignees || [],
        checklist: row.checklist || []
      });
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    setTask(null);
    setForm(null);
    setComment('');
    setTime({ hours: '', entry_date: today(), note: '' });
    if (taskId) load(taskId);
  }, [taskId]);

  const set = (key: string, value: any) => setForm((current: any) => ({ ...current, [key]: value }));
  const toggle = (userId: string) => set('assignees', form.assignees.includes(userId)
    ? form.assignees.filter((item: string) => item !== userId)
    : [...form.assignees, userId]);

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await api.put(`/api/projects/tasks/${task.id}`, {
          ...form,
          due_date: form.due_date || null,
          estimated_hours: form.estimated_hours === '' ? null : Number(form.estimated_hours)
        });
        await Promise.all([load(task.id), onChanged()]);
        toast.success('Task saved', { detail: form.title });
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const remove = () => run(async () => {
    if (!window.confirm(`Delete "${task.title}"? Its comments go too.`)) return;
    try {
      await api.delete(`/api/projects/tasks/${task.id}`);
      await onChanged();
      toast.success('Task deleted', { detail: task.title });
      onClose();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const addComment = (event: FormEvent) => {
    event.preventDefault();
    if (!comment.trim()) return;
    return run(async () => {
      try {
        await api.post(`/api/projects/tasks/${task.id}/comments`, { body: comment });
        setComment('');
        await Promise.all([load(task.id), onChanged()]);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const logTime = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await api.post('/api/projects/time', {
          project_id: task.project_id, task_id: task.id, entry_date: time.entry_date, hours: Number(time.hours), note: time.note
        });
        toast.success('Time logged', { detail: `${time.hours} hours on ${task.title}. Send your week for approval from Timesheet.` });
        setTime({ hours: '', entry_date: today(), note: '' });
        await Promise.all([load(task.id), onChanged()]);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Drawer open={!!taskId} title={task?.title || 'Task'} subtitle={task?.project_name} onClose={onClose}>
      {!task || !form ? (error ? <ErrorNotice message={error} onRetry={() => { if (taskId) load(taskId); }} /> : <SkeletonText lines={3} />) : (
        <div className="stack">
          <form onSubmit={save}>
            <fieldset disabled={!editable || busy} style={{ border: 0, padding: 0, margin: 0 }}>
              <div className="form-grid">
                <label style={{ gridColumn: '1 / -1' }}>Title<input required maxLength={300} value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
                <label>Stage
                  <select value={form.stage_id} onChange={(e) => set('stage_id', e.target.value)}>
                    {stages.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
                  </select>
                </label>
                <label>Priority
                  <select value={form.priority} onChange={(e) => set('priority', e.target.value)}>
                    {Object.entries(PRIORITY_LABELS).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
                  </select>
                </label>
                <label>Due<input type="date" value={form.due_date} onChange={(e) => set('due_date', e.target.value)} /></label>
                <label>Estimate (hours)<input type="number" min="0" step="0.25" value={form.estimated_hours} onChange={(e) => set('estimated_hours', e.target.value)} /></label>
                <label style={{ gridColumn: '1 / -1' }}>Description<textarea rows={3} maxLength={10000} value={form.description} onChange={(e) => set('description', e.target.value)} /></label>
              </div>
              {people.length > 0 && (
                <div style={{ display: 'grid', gap: 6, marginTop: 14 }}>
                  <span className="stat-label">Who is doing it</span>
                  <div className={s.people} role="group" aria-label="Who is doing it">
                    {people.map((person) => (
                      <button key={person.user_id} type="button" className={s.personChip} aria-pressed={form.assignees.includes(person.user_id)} onClick={() => toggle(person.user_id)}>
                        <Avatar name={person.name} size={22} />{person.is_me ? `${person.name} (me)` : person.name}
                      </button>
                    ))}
                  </div>
                </div>
              )}
              <div style={{ display: 'grid', gap: 6, marginTop: 14 }}>
                <span className="stat-label">Checklist{form.checklist.length > 0 && ` · ${form.checklist.filter((item: any) => item.done).length} of ${form.checklist.length}`}</span>
                <div className={s.checklist}>
                  {form.checklist.map((item: any, index: number) => (
                    <div key={item.id || index} className={s.checkItem}>
                      <input type="checkbox" aria-label={`Done: ${item.text}`} checked={!!item.done}
                        onChange={() => set('checklist', form.checklist.map((row: any, i: number) => (i === index ? { ...row, done: !row.done } : row)))} />
                      <span className={item.done ? s.done : ''} style={{ flex: 1 }}>{item.text}</span>
                      <button type="button" className={s.iconButton} aria-label={`Remove ${item.text}`}
                        onClick={() => set('checklist', form.checklist.filter((_: any, i: number) => i !== index))}><Icon name="x" size={14} /></button>
                    </div>
                  ))}
                  <input aria-label="Add a checklist item" placeholder="Add an item and press Enter" maxLength={300}
                    onKeyDown={(e) => {
                      const input = e.currentTarget;
                      if (e.key !== 'Enter' || !input.value.trim()) return;
                      e.preventDefault();
                      set('checklist', [...form.checklist, { text: input.value.trim(), done: false }]);
                      input.value = '';
                    }} />
                </div>
              </div>
              {editable && (
                <div className="form-actions">
                  <button className="primary">Save task</button>
                  <button type="button" className="danger" onClick={remove}>Delete</button>
                </div>
              )}
            </fieldset>
          </form>

          <ErrorNotice message={error} />

          {editable && (
            <section className={s.section}>
              <h3>Log time</h3>
              <form onSubmit={logTime} className="form-grid">
                <label>Hours<input required type="number" min="0.25" max="24" step="0.25" value={time.hours} onChange={(e) => setTime({ ...time, hours: e.target.value })} /></label>
                <label>Day<input required type="date" value={time.entry_date} onChange={(e) => setTime({ ...time, entry_date: e.target.value })} /></label>
                <label style={{ gridColumn: '1 / -1' }}>Note<input maxLength={1000} value={time.note} onChange={(e) => setTime({ ...time, note: e.target.value })} /></label>
                <div><button disabled={busy}>Log time</button></div>
              </form>
            </section>
          )}

          <section className={s.section}>
            <h3>Time on this task</h3>
            {(task.time || []).length === 0 ? <p className="muted">No time logged yet.</p> : (
              <table>
                <thead><tr><th>Day</th><th>Person</th><th>Hours</th><th>Status</th></tr></thead>
                <tbody>
                  {task.time.map((row: any) => (
                    <tr key={row.id}><td>{formatDate(row.entry_date)}</td><td>{row.person}</td><td className="num">{Number(row.hours)}</td><td><TimeStatus status={row.status} /></td></tr>
                  ))}
                </tbody>
              </table>
            )}
          </section>

          <section className={s.section}>
            <h3>Comments</h3>
            {(task.comments || []).length === 0 && <p className="muted" style={{ margin: 0 }}>No comments yet. Ask a question or share an update.</p>}
            <ul style={{ listStyle: 'none', padding: 0, margin: 0, display: 'grid', gap: 14 }}>
              {(task.comments || []).map((row: any) => (
                <li key={row.id} className={s.comment}>
                  <Avatar name={row.author_name || 'Someone'} size={28} />
                  <div>
                    <div className={s.commentMeta}><strong style={{ color: 'var(--text)' }}>{row.author_name}</strong> · {new Date(row.created_at).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })}</div>
                    <div className={s.commentBody}>{row.body}</div>
                  </div>
                </li>
              ))}
            </ul>
            {editable && (
              <form onSubmit={addComment} style={{ display: 'flex', gap: 6, marginTop: 10 }}>
                <input aria-label="Write a comment" placeholder="Write a comment" maxLength={5000} value={comment} onChange={(e) => setComment(e.target.value)} style={{ flex: 1, minWidth: 0 }} />
                <button disabled={busy || !comment.trim()}>Post</button>
              </form>
            )}
          </section>
        </div>
      )}
    </Drawer>
  );
}

function Billing({ detail, onChanged }: { detail: any; onChanged: () => Promise<void> }) {
  const { project } = detail;
  const [unbilled, setUnbilled] = useState<any>(null);
  const [profit, setProfit] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const [lines, money_] = await Promise.all([
        api.get(`/api/projects/${project.id}/unbilled`),
        api.get(`/api/projects/${project.id}/profitability`)
      ]);
      setUnbilled(lines);
      setProfit((money_.projects || [])[0] ? { ...(money_.projects || [])[0], can_see_cost: money_.can_see_cost } : null);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, [project.id]);

  const invoice = () => run(async () => {
    try {
      const result = await api.post(`/api/projects/${project.id}/invoice`, { group: 'task', due_days: 30 });
      toast.success('Draft invoice made', { detail: `${result.invoice_number} for ${money(result.amount)}. Check it, then send it from Accounting.` });
      await Promise.all([load(), onChanged()]);
    } catch (err: any) {
      setError(err.message);
    }
  });

  const stats = profit?.stats || project.stats || {};
  const revenue = project.billing_type === 'fixed' ? Number(project.fixed_price || 0) : Number(stats.spend || 0);
  const cost = Number(profit?.cost || 0);

  return (
    <div className="stack">
      <ErrorNotice message={error} onRetry={load} />
      <div className="stats">
        <div className="card"><span className="stat-label">{project.billing_type === 'fixed' ? 'Fixed price' : 'Value of time'}</span><span className="stat-value">{money(revenue)}</span></div>
        <div className="card"><span className="stat-label">Invoiced so far</span><span className="stat-value">{money(stats.invoiced)}</span></div>
        {profit?.can_see_cost && (
          <div className="card">
            <span className="stat-label">Cost of people's time</span>
            <span className="stat-value">{money(cost)}</span>
            {profit.people_without_cost > 0 && <span className="muted">{profit.people_without_cost} people have no cost rate yet</span>}
          </div>
        )}
        {profit?.can_see_cost && (
          <div className="card"><span className="stat-label">Profit so far</span><span className="stat-value">{money(revenue - cost)}</span></div>
        )}
      </div>

      <div className="card">
        <div className="page-head" style={{ marginBottom: 8 }}>
          <div>
            <h2 style={{ margin: 0 }}>Approved time not yet billed</h2>
            <p className="muted" style={{ margin: 0 }}>Only approved time shows here. Approve time under Approvals first.</p>
          </div>
          {detail.can_bill && project.billing_type === 'time_materials' && (
            <button className="primary" disabled={busy || !unbilled || !unbilled.entries} onClick={invoice}>Make draft invoice</button>
          )}
        </div>
        {!unbilled ? <SkeletonText lines={3} /> : unbilled.lines.length === 0 ? (
          <EmptyState compact icon="invoice" title="Nothing to bill" line={project.billing_type === 'time_materials' ? 'Log time on tasks, send it for approval, and it shows up here ready to invoice.' : 'This project is not billed by the hour.'} />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Task</th><th>Hours</th><th>Rate</th><th>Amount</th></tr></thead>
              <tbody>
                {unbilled.lines.map((line: any) => (
                  <tr key={line.key}><td className="wrap">{line.label}</td><td className="num">{Number(line.hours)}</td><td className="num">{money(line.rate)}</td><td className="num">{money(line.amount)}</td></tr>
                ))}
                <tr><td><strong>Total</strong></td><td className="num"><strong>{Number(unbilled.hours)}</strong></td><td /><td className="num"><strong>{money(unbilled.amount)}</strong></td></tr>
              </tbody>
            </table>
          </div>
        )}
      </div>

      <div className="card">
        <h2 style={{ marginTop: 0 }}>Invoices from this project</h2>
        {(detail.invoices || []).length === 0 ? <p className="muted">None yet.</p> : (
          <ul>
            {detail.invoices.map((row: any) => (
              <li key={row.id || row.invoice_id}>
                <Link href={`/saas/accounting/invoice/${row.invoice_id || row.id}`}>{row.invoice_number || 'Invoice'}</Link>
                {row.amount !== undefined && <> · {money(row.amount)}</>}{row.status && <> · {row.status}</>}
              </li>
            ))}
          </ul>
        )}
      </div>
    </div>
  );
}
