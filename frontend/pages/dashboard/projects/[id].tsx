import Link from 'next/link';
import { useRouter } from 'next/router';
import { DragEvent, FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { Avatar, Avatars, BILLING_LABELS, BudgetMeter, Health, PRIORITY_LABELS, PriorityFlag, ProjectForm, ProjectStatus, TimeStatus, stageTone } from '@/components/ProjectForms';
import ProjectsNav from '@/components/ProjectsNav';
import ProjectTimeline from '@/components/ProjectTimeline';
import ProjectClientShare from '@/components/ProjectClientShare';
import ProjectForecast from '@/components/ProjectForecast';
import { FieldChips, FieldManager, TaskFields, fieldFilterChoices, matchesFieldFilter } from '@/components/ProjectFields';
import RepeatTask from '@/components/RepeatTask';
import MentionInput, { mentionedIds, withMentions } from '@/components/MentionInput';
import { RunningTimer, TaskTimer } from '@/components/TaskTimer';
import { SkeletonStats, SkeletonText } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { CompareBars, ShareBar, Tone } from '@/components/ui/DataViz';
import { toast } from '@/components/Toast';
import { api, formatDate, money, queryId, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import { RecordChatButton } from '@/components/DiscussWork';
import RelatedSheets from '@/components/sheets/RelatedSheets';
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
  const [view, setViewState] = useState<View>('board');
  const [editing, setEditing] = useState(false);
  const [sharing, setSharing] = useState(false);
  const [openTask, setOpenTask] = useState<string | null>(null);
  const [filter, setFilter] = useState<TaskFilter>('all');
  const [fieldFilter, setFieldFilter] = useState('');
  const [managingFields, setManagingFields] = useState(false);
  const [search, setSearch] = useState('');

  // Deep link: /dashboard/projects/<id>?view=timeline
  useEffect(() => {
    const wanted = router.query.view;
    if (typeof wanted === 'string' && VIEWS.includes(wanted as View)) setViewState(wanted as View);
  }, [router.query.view]);
  // Deep link from an alert: /dashboard/projects/<id>?task=<task id> opens that task
  useEffect(() => {
    const wanted = router.query.task;
    if (typeof wanted === 'string' && wanted) setOpenTask(wanted);
  }, [router.query.task]);
  const setView = (next: View) => {
    setViewState(next);
    router.replace({ pathname: router.pathname, query: { id: router.query.id, ...(next === 'board' ? {} : { view: next }) } }, undefined, { shallow: true });
  };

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
  const now = today();
  const me = people.find((row) => row.is_me)?.user_id;
  const isLate = (task: any) => !task.is_done && task.due_date && task.due_date < now;
  const tests: Record<TaskFilter, (task: any) => boolean> = {
    all: () => true,
    late: isLate,
    mine: (task) => !!me && (task.assignees || []).includes(me),
    open: (task) => !task.is_done
  };
  const taskCounts = Object.fromEntries((Object.keys(tests) as TaskFilter[]).map((key) => [key, tasks.filter(tests[key]).length])) as Record<TaskFilter, number>;
  const words = search.trim().toLowerCase();
  const fields: any[] = detail.fields || [];
  const fieldChoices = fieldFilterChoices(fields);
  const activeFieldFilter = fieldChoices.some((c) => c.key === fieldFilter) ? fieldFilter : '';
  const shownTasks = tasks.filter(tests[filter]).filter((task: any) => !activeFieldFilter || matchesFieldFilter(task, activeFieldFilter)).filter((task: any) => !words || `${task.title} ${task.description || ''}`.toLowerCase().includes(words));
  const clearFilters = () => { setFilter('all'); setSearch(''); setFieldFilter(''); };
  // Open tasks waiting on unfinished tasks, worked out from all tasks so filters don't hide a blocker.
  const taskById = new Map<string, any>(tasks.map((task: any) => [task.id, task]));
  const waitingOn = new Map<string, string[]>();
  for (const task of tasks) {
    if (task.is_done) continue;
    const open = (task.blocked_by || []).map((b: string) => taskById.get(b)).filter((b: any) => b && !b.is_done).map((b: any) => b.title);
    if (open.length) waitingOn.set(task.id, open);
  }
  // Subtasks live inside their parent card. With no filter or search the board shows top-level
  // tasks only; once you filter, matching subtasks show too, labelled with their parent.
  const subtaskCounts = new Map<string, { done: number; total: number }>();
  const parentTitles = new Map<string, string>();
  for (const task of tasks) {
    if (!task.parent_id) continue;
    const row = subtaskCounts.get(task.parent_id) || { done: 0, total: 0 };
    subtaskCounts.set(task.parent_id, { done: row.done + (task.is_done ? 1 : 0), total: row.total + 1 });
    parentTitles.set(task.id, taskById.get(task.parent_id)?.title || 'another task');
  }
  const boardTasks = filter === 'all' && !words && !activeFieldFilter ? shownTasks.filter((task: any) => !task.parent_id) : shownTasks;
  const stageParts = perStage.filter((row: any) => row.count).map((row: any, index: number, all: any[]) => ({
    label: `${row.stage.name} ${row.count}`, amount: row.count,
    tone: (row.stage.is_done || row.stage.id === sortedStages[sortedStages.length - 1]?.id ? 'good' : index === 0 && all.length > 1 ? 'neutral' : 'accent') as Tone
  }));
  const daySpan = (a: string, b: string) => (Date.parse(`${b}T00:00:00Z`) - Date.parse(`${a}T00:00:00Z`)) / 86400000;
  const elapsed = project.start_date && project.end_date && daySpan(project.start_date, project.end_date) > 0
    ? Math.max(0, Math.min(100, (daySpan(project.start_date, now) / daySpan(project.start_date, project.end_date)) * 100)) : null;
  const progress = Math.round(Number(stats.progress || 0));
  const behind = elapsed !== null && project.status !== 'done' && elapsed - progress >= 15;
  const pastEnd = project.end_date && project.end_date < now && !['done', 'cancelled'].includes(project.status);
  const overBudget = project.budget_hours && Number(stats.hours || 0) > Number(project.budget_hours);
  const attention: string[] = [
    ...(stats.tasks_overdue ? [`${stats.tasks_overdue} task${stats.tasks_overdue === 1 ? ' is' : 's are'} overdue`] : []),
    ...(pastEnd ? [`the end date (${formatDate(project.end_date)}) has passed`] : []),
    ...(behind ? [`work is ${Math.round(elapsed! - progress)} points behind the calendar`] : []),
    ...(overBudget ? ['hours are over budget'] : [])
  ];
  const rate = project.billing_type === 'time_materials' && project.hourly_rate ? `${money(project.hourly_rate)} an hour`
    : project.billing_type === 'fixed' && project.fixed_price ? `Fixed ${money(project.fixed_price)}` : BILLING_LABELS[project.billing_type];

  return (
    <div className="stack">
      <ProjectsNav />
      <header className={s.hero}>
        <div className={s.heroTop}>
          <div style={{ minWidth: 0 }}>
            <div className={s.crumbs}><Link href="/dashboard/projects">Projects</Link><Icon name="chevron-right" size={12} /><span>{project.number}</span></div>
            <h1 className={s.heroTitle}>{project.name} <RecordChatButton recordKey={`project:${project.id}`} title={`${project.number || ''} ${project.name}`.trim()} link={`/dashboard/projects/${project.id}`} /></h1>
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
            {canEdit && detail.can_lead && <button type="button" onClick={() => setEditing(true)}><Icon name="settings" size={15} /> Edit project</button>}
            {canEdit && detail.can_lead && <button type="button" onClick={() => setManagingFields(true)}>Custom fields{fields.length ? ` (${fields.length})` : ''}</button>}
            {canEdit && <Link href={`/dashboard/projects/templates?copy=${project.id}`} className="button"><Icon name="copy" size={15} /> Copy</Link>}
            {canEdit && <Link href={`/dashboard/projects/templates?save=${project.id}`} className="button">Save as template</Link>}
            {canEdit && detail.can_lead && <button type="button" onClick={() => setSharing(true)}>{project.shared ? 'Client view (shared)' : 'Share with client'}</button>}
          </div>
        </div>
        {project.description && <p className="muted" style={{ margin: 0, maxWidth: '72ch' }}>{project.description}</p>}
      </header>

      <p className={s.headline}>
        {progress}% done, {stats.tasks_done || 0} of {stats.tasks_total || 0} tasks
        {elapsed !== null && project.status !== 'done' ? `, ${Math.round(elapsed)}% of the time used` : ''}{attention.length ? '.' : ', on schedule.'}
      </p>
      {attention.length > 0 && (
        <div className={`${s.callout} ${stats.tasks_overdue || pastEnd ? s.calloutDanger : ''}`} role="status">
          <span><b>Needs attention:</b> {attention.join(', ')}.</span>
          {taskCounts.late > 0 && <button type="button" className="small always" onClick={() => { setFilter('late'); if (view === 'billing') setView('board'); }}>Show late tasks</button>}
        </div>
      )}
      {!attention.length && Number(stats.unbilled || 0) > 0 && (
        <div className={`${s.callout} ${s.calloutGood}`} role="status">
          <span><b>{money(stats.unbilled)} is ready to bill.</b> Approved time is waiting for an invoice.</span>
          {view !== 'billing' && <button type="button" className="small always" onClick={() => setView('billing')}>Bill it</button>}
        </div>
      )}

      <div className={s.tiles}>
        <div className={s.tile}>
          <span className={s.tileLabel}>Progress</span>
          <span className={s.tileValue}>{Math.round(Number(stats.progress || 0))}%</span>
          {tasks.length > 0 && <ShareBar title="Tasks by stage" total={tasks.length} fmt={(n) => `${n} task${n === 1 ? '' : 's'}`} parts={stageParts} />}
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
        <button type="button" className={s.tile} onClick={() => setView('billing')}>
          <span className={s.tileLabel}>Ready to bill</span>
          <span className={s.tileValue}>{money(stats.unbilled)}</span>
          <span className={s.tileNote}>{money(stats.invoiced)} invoiced · {Number(stats.hours_waiting || 0)} h waiting</span>
        </button>
      </div>

      {elapsed !== null && project.status !== 'done' && (
        <div className="card">
          <CompareBars rows={[
            { label: 'Time used', pct: elapsed, tone: pastEnd ? 'danger' : 'neutral' },
            { label: 'Work done', pct: progress, tone: behind ? 'warn' : 'good' }
          ]} note={behind ? 'Work is behind the calendar. Look at late and unassigned tasks first.' : 'Work is keeping pace with the calendar.'} />
        </div>
      )}

      <RunningTimer onOpen={setOpenTask} onLogged={load} />

      <ProjectForecast projectId={project.id} refreshKey={`${stats.hours || 0}-${stats.tasks_done || 0}-${project.budget_hours || ''}-${project.budget_amount || ''}-${project.end_date || ''}-${project.status}`} />

      <div className={s.toolbar}>
        <Segmented label="View" value={view} onChange={setView}
          options={[{ value: 'board', label: 'Board' }, { value: 'list', label: 'List' }, { value: 'timeline', label: 'Timeline' }, { value: 'billing', label: 'Time and billing' }]} />
        <span className={s.toolbarEnd} aria-live="polite">{view === 'billing' ? `${stats.tasks_done || 0} of ${stats.tasks_total || 0} tasks done` : `${shownTasks.length} of ${tasks.length} tasks shown`}</span>
      </div>
      {view !== 'billing' && tasks.length > 0 && (
        <div className={s.toolbar}>
          <input type="search" aria-label="Search tasks" placeholder="Search tasks" value={search} onChange={(e) => setSearch(e.target.value)} />
          <Segmented label="Show tasks" size="sm" value={filter} onChange={setFilter}
            options={[
              { value: 'all', label: `All ${taskCounts.all}` },
              { value: 'open', label: `Open ${taskCounts.open}` },
              { value: 'late', label: `Late ${taskCounts.late}` },
              ...(me ? [{ value: 'mine' as TaskFilter, label: `Mine ${taskCounts.mine}` }] : [])
            ]} />
          {fieldChoices.length > 0 && (
            <select aria-label="Filter by custom field" value={activeFieldFilter} onChange={(e) => setFieldFilter(e.target.value)}>
              <option value="">Any field value</option>
              {fieldChoices.map((c) => <option key={c.key} value={c.key}>{c.label}</option>)}
            </select>
          )}
          {(filter !== 'all' || search || activeFieldFilter) && <button type="button" className="small ghost always" onClick={clearFilters}>Clear filters</button>}
        </div>
      )}

      <ErrorNotice message={error} onRetry={() => load()} />

      {view === 'billing' ? (
        <Billing detail={detail} onChanged={load} />
      ) : tasks.length > 0 && shownTasks.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="No tasks match" line="Try another word or filter." action={{ label: 'Clear filters', onClick: clearFilters }} /></div>
      ) : view === 'timeline' ? (
        <ProjectTimeline stages={sortedStages} tasks={shownTasks} milestones={detail.milestones || []} editable={!!editable} names={names} onOpen={setOpenTask} onChanged={load} />
      ) : (
        <Board stages={sortedStages} tasks={boardTasks} allTasks={tasks} projectId={project.id} editable={!!editable} names={names} list={view === 'list'} onChanged={load} onOpen={setOpenTask} waitingOn={waitingOn} subtaskCounts={subtaskCounts} parentTitles={parentTitles} fields={fields} people={people} />
      )}

      <RelatedSheets kind="project" id={project.id} name={project.name} />

      {managingFields && <FieldManager open projectId={project.id} fields={fields} onClose={() => setManagingFields(false)} onChanged={load} />}
      {editing && <ProjectForm project={project} onClose={() => setEditing(false)} onSaved={load} />}
      {sharing && <ProjectClientShare projectId={project.id} onClose={() => { setSharing(false); load(); }} />}
      <TaskDrawer taskId={openTask} stages={sortedStages} tasks={tasks} people={people} fields={fields} editable={!!editable} onClose={() => setOpenTask(null)} onChanged={load} onOpen={setOpenTask} />
    </div>
  );
}

type View = 'board' | 'list' | 'timeline' | 'billing';
const VIEWS: View[] = ['board', 'list', 'timeline', 'billing'];
type TaskFilter = 'all' | 'open' | 'late' | 'mine';

function TaskMeta({ task, names, waiting, subs, parent, fields, people }: {
  task: any; names: Map<string, string>; waiting?: string[]; subs?: { done: number; total: number }; parent?: string; fields?: any[]; people?: any[];
}) {
  const now = today();
  const late = !task.is_done && task.due_date && task.due_date < now;
  const checklist: any[] = task.checklist || [];
  return (
    <>
      {parent && <span title={`Subtask of ${parent}`}>↳ {parent}</span>}
      {subs && <span title="Subtasks done"><Icon name="projects" size={12} />{subs.done} of {subs.total} subtasks</span>}
      {waiting && waiting.length > 0 && <span className={s.late} title={`Waiting on: ${waiting.join(', ')}`}>Blocked · waits on {waiting.length}</span>}
      <PriorityFlag priority={task.priority} />
      {fields && fields.length > 0 && <FieldChips fields={fields} task={task} people={people || []} />}
      {task.due_date && <span className={late ? s.late : ''}><Icon name="scheduler" size={12} />{late ? 'Late · ' : ''}{formatDate(task.due_date)}</span>}
      {(task.estimated_hours || task.logged_hours) ? <span><Icon name="clock" size={12} />{Number(task.logged_hours || 0)}/{Number(task.estimated_hours || 0)} h</span> : null}
      {checklist.length > 0 && <span><Icon name="check" size={12} />{checklist.filter((item) => item.done).length} of {checklist.length}</span>}
      {task.comment_count > 0 && <span><Icon name="chat" size={12} />{task.comment_count}</span>}
      {(task.assignees || []).length > 0 && <Avatars names={task.assignees.map((id: string) => names.get(id) || 'Someone')} size={20} />}
    </>
  );
}

function Board({ stages, tasks, allTasks, projectId, editable, names, list, onChanged, onOpen, waitingOn, subtaskCounts, parentTitles, fields, people }: {
  stages: any[]; tasks: any[]; projectId: string; editable: boolean; names: Map<string, string>; list: boolean;
  onChanged: () => Promise<void>; onOpen: (id: string) => void; waitingOn: Map<string, string[]>; allTasks: any[];
  subtaskCounts: Map<string, { done: number; total: number }>; parentTitles: Map<string, string>; fields: any[]; people: any[];
}) {
  const { busy, run } = useSubmit();
  const [drafts, setDrafts] = useState<Record<string, string>>({});
  const [adding, setAdding] = useState<string | null>(null);
  const [dragId, setDragId] = useState<string | null>(null);
  const [dropAt, setDropAt] = useState<{ stageId: string; index: number } | null>(null);

  const move = (task: any, stageId: string, index = 0) => run(async () => {
    try {
      await api.post(`/api/projects/tasks/${task.id}/move`, { stage_id: stageId, index });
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
      <button disabled={busy || !(drafts[stage.id] || '').trim()} aria-busy={busy || undefined}>{busy ? 'Adding…' : 'Add'}</button>
      <button type="button" className="ghost" onClick={() => setAdding(null)} aria-label="Cancel adding a task">Cancel</button>
    </form>
  ) : (
    <button type="button" className={s.addGhost} onClick={() => setAdding(stage.id)} aria-label={`Add task to ${stage.name}`}><Icon name="plus" size={14} /> Add task</button>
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
                <div key={task.id} className={s.row} onClick={(e) => { if (!(e.target as HTMLElement).closest('select')) onOpen(task.id); }}>
                  <div style={{ display: 'grid', gap: 4, minWidth: 0 }}>
                    <button type="button" className={s.rowTitle} onClick={(e) => { e.stopPropagation(); onOpen(task.id); }}>{task.title}</button>
                    <div className={s.cardMeta}><TaskMeta task={task} names={names} waiting={waitingOn.get(task.id)} subs={subtaskCounts.get(task.id)} parent={parentTitles.get(task.id)} fields={fields} people={people} /></div>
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

  const endDrag = () => { setDragId(null); setDropAt(null); };
  const drop = (stageId: string, index: number) => {
    const task = tasks.find((row) => row.id === dragId);
    endDrag();
    if (!task) return;
    // The board may hide tasks (subtasks, filters). The server counts slots over every task in the
    // stage with the moved card taken out, so map the visible slot onto that full list.
    const byPos = (a: any, b: any) => a.position - b.position;
    const visible = tasks.filter((row) => row.stage_id === stageId).sort(byPos);
    const full = allTasks.filter((row) => row.stage_id === stageId && row.id !== task.id).sort(byPos);
    const before = visible.slice(0, index).filter((row) => row.id !== task.id);
    const after = visible.slice(index).filter((row) => row.id !== task.id);
    const target = after.length ? full.findIndex((row) => row.id === after[0].id)
      : before.length ? full.findIndex((row) => row.id === before[before.length - 1].id) + 1 : full.length;
    const fromFull = allTasks.filter((row) => row.stage_id === stageId).sort(byPos).findIndex((row) => row.id === task.id);
    if (task.stage_id === stageId && fromFull === target) return;
    move(task, stageId, Math.max(0, target));
  };
  const lineStyle = { boxShadow: '0 -3px 0 0 var(--accent, #2563eb)' };

  return (
    <div className={s.board}>
      {stages.map((stage, index) => {
        const items = tasks.filter((task) => task.stage_id === stage.id).sort((a, b) => a.position - b.position);
        const columnDrop = editable && dragId ? {
          onDragOver: (e: DragEvent) => { e.preventDefault(); if (dropAt?.stageId !== stage.id) setDropAt({ stageId: stage.id, index: items.length }); },
          onDrop: (e: DragEvent) => { e.preventDefault(); drop(stage.id, dropAt?.stageId === stage.id ? dropAt.index : items.length); }
        } : {};
        return (
          <section key={stage.id} className={s.column} {...columnDrop}
            style={{ ['--tone' as any]: stageTone(stage, index, stages.length), ...(dragId && dropAt?.stageId === stage.id ? { outline: '2px dashed var(--accent, #2563eb)', outlineOffset: -2 } : {}) }} aria-label={stage.name}>
            <div className={s.columnHead}>
              <span style={{ display: 'flex', alignItems: 'center', gap: 8 }}><span className={s.stagePill}>{stage.name}</span><span className={s.count}>{items.length}</span></span>
              {editable && <button type="button" className={s.iconButton} aria-label={`Add task to ${stage.name}`} onClick={() => setAdding(stage.id)}><Icon name="plus" size={16} /></button>}
            </div>
            {items.length === 0 && adding !== stage.id && <div className={s.empty}>{editable ? 'Nothing here yet. Use “Add task” below.' : 'Nothing here yet'}</div>}
            {items.map((task, at) => {
              const late = !task.is_done && task.due_date && task.due_date < today();
              const lineHere = dragId && dragId !== task.id && dropAt?.stageId === stage.id && dropAt.index === at;
              return (
                <article key={task.id} className={`${s.card} ${late ? s.isLate : ''} ${task.is_done ? s.isDone : ''}`}
                  draggable={editable && !busy}
                  onDragStart={(e) => { e.dataTransfer.effectAllowed = 'move'; e.dataTransfer.setData('text/plain', task.id); setDragId(task.id); }}
                  onDragEnd={endDrag}
                  onDragOver={editable && dragId ? (e) => {
                    e.preventDefault(); e.stopPropagation();
                    const box = e.currentTarget.getBoundingClientRect();
                    const index = e.clientY > box.top + box.height / 2 ? at + 1 : at;
                    if (dropAt?.stageId !== stage.id || dropAt.index !== index) setDropAt({ stageId: stage.id, index });
                  } : undefined}
                  style={{ cursor: editable ? 'grab' : undefined, opacity: dragId === task.id ? 0.4 : undefined, ...(lineHere ? lineStyle : {}) }}>
                  <button type="button" className={s.cardTitle} onClick={() => onOpen(task.id)}>{task.title}</button>
                  <div className={s.cardMeta}><TaskMeta task={task} names={names} waiting={waitingOn.get(task.id)} subs={subtaskCounts.get(task.id)} parent={parentTitles.get(task.id)} fields={fields} people={people} /></div>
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

function TaskDrawer({ taskId, stages, tasks, people, fields, editable, onClose, onChanged, onOpen }: {
  taskId: string | null; stages: any[]; tasks: any[]; people: any[]; fields: any[]; editable: boolean; onClose: () => void; onChanged: () => Promise<void>;
  onOpen: (id: string) => void;
}) {
  const [task, setTask] = useState<any>(null);
  const [form, setForm] = useState<any>(null);
  const [comment, setComment] = useState('');
  const [time, setTime] = useState({ hours: '', entry_date: today(), note: '' });
  const [error, setError] = useState('');
  const [confirming, setConfirming] = useState(false);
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
        start_date: row.start_date || '',
        due_date: row.due_date || '',
        blocked_by: row.blocked_by || [],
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
    setConfirming(false);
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
          start_date: form.start_date || null,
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
        await api.post(`/api/projects/tasks/${task.id}/comments`, { body: comment, mentions: mentionedIds(comment, people) });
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
                <label>Start<input type="date" value={form.start_date} onChange={(e) => set('start_date', e.target.value)} /></label>
                <label>Due<input type="date" value={form.due_date} onChange={(e) => set('due_date', e.target.value)} /></label>
                <label>Estimate (hours)<input type="number" min="0" step="0.25" value={form.estimated_hours} onChange={(e) => set('estimated_hours', e.target.value)} /></label>
                <label style={{ gridColumn: '1 / -1' }}>Description<textarea rows={3} maxLength={10000} value={form.description} onChange={(e) => set('description', e.target.value)} /></label>
              </div>
              {tasks.some((row) => row.id !== task.id) && (
                <div style={{ display: 'grid', gap: 6, marginTop: 14 }}>
                  <span className="stat-label">Waits on{form.blocked_by.length > 0 && ` · ${form.blocked_by.length}`}</span>
                  {tasks.some((row) => form.blocked_by.includes(row.id) && !row.is_done) && (
                    <p className="notice" role="status">Blocked: {tasks.filter((row) => form.blocked_by.includes(row.id) && !row.is_done).map((row) => row.title).join(', ')} must be done first.</p>
                  )}
                  <div className={s.people} role="group" aria-label="Tasks this one waits on">
                    {tasks.filter((row) => row.id !== task.id).map((row) => (
                      <button key={row.id} type="button" className={s.personChip} aria-pressed={form.blocked_by.includes(row.id)}
                        onClick={() => set('blocked_by', form.blocked_by.includes(row.id) ? form.blocked_by.filter((b: string) => b !== row.id) : [...form.blocked_by, row.id])}>
                        {row.title}{row.is_done ? ' (done)' : ''}
                      </button>
                    ))}
                  </div>
                </div>
              )}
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
                  <button className="primary" aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save task'}</button>
                  {!confirming && <button type="button" className="danger" onClick={() => setConfirming(true)}>Delete</button>}
                </div>
              )}
              {editable && confirming && (
                <div className={`${s.callout} ${s.calloutDanger}`} role="alert">
                  <span><b>Delete “{task.title}”?</b> Its comments go too. This cannot be undone.</span>
                  <span style={{ display: 'flex', gap: 'var(--s-2)', marginLeft: 'auto' }}>
                    <button type="button" className="danger small always" onClick={remove}>{busy ? 'Deleting…' : 'Yes, delete'}</button>
                    <button type="button" className="small always" onClick={() => setConfirming(false)}>Keep it</button>
                  </span>
                </div>
              )}
            </fieldset>
          </form>

          <ErrorNotice message={error} />

          <TaskFields fields={fields} task={task} people={people} editable={editable} onSaved={async () => { await Promise.all([load(task.id), onChanged()]); }} />

          <Subtasks task={task} tasks={tasks} stages={stages} editable={editable} onOpen={onOpen} onChanged={onChanged} />

          <RepeatTask task={task} editable={editable} onChanged={async () => { await Promise.all([load(task.id), onChanged()]); }} />

          {editable && (
            <section className={s.section}>
              <h3>Log time</h3>
              <TaskTimer taskId={task.id} editable={editable} onLogged={async () => { await Promise.all([load(task.id), onChanged()]); }} />
              <p className="stat-label" style={{ margin: 'var(--s-2) 0' }}>Or type the hours in:</p>
              <form onSubmit={logTime} className="form-grid">
                <label>Hours<input required type="number" min="0.25" max="24" step="0.25" value={time.hours} onChange={(e) => setTime({ ...time, hours: e.target.value })} /></label>
                <label>Day<input required type="date" value={time.entry_date} onChange={(e) => setTime({ ...time, entry_date: e.target.value })} /></label>
                <label style={{ gridColumn: '1 / -1' }}>Note<input maxLength={1000} value={time.note} onChange={(e) => setTime({ ...time, note: e.target.value })} /></label>
                <div><button disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Log time'}</button></div>
              </form>
            </section>
          )}

          <section className={s.section}>
            <h3>Time on this task</h3>
            {(task.time || []).length === 0 ? <p className="muted">No time logged yet.</p> : (
              <table>
                <thead><tr><th scope="col">Day</th><th scope="col">Person</th><th scope="col" className="num">Hours</th><th scope="col">Status</th></tr></thead>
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
                    <div className={s.commentBody}>{withMentions(row.body, people)}</div>
                  </div>
                </li>
              ))}
            </ul>
            {editable && (
              <form onSubmit={addComment} style={{ display: 'flex', gap: 6, marginTop: 10 }}>
                <MentionInput label="Write a comment" placeholder="Write a comment. Type @ to mention someone" value={comment} onChange={setComment} people={people} />
                <button disabled={busy || !comment.trim()} aria-busy={busy || undefined}>{busy ? 'Posting…' : 'Post'}</button>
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
            <button type="button" className="primary" disabled={busy || !unbilled || !unbilled.entries} aria-busy={busy || undefined} onClick={invoice}>{busy ? 'Making invoice…' : `Make draft invoice${unbilled?.amount ? ` for ${money(unbilled.amount)}` : ''}`}</button>
          )}
        </div>
        {!unbilled ? <SkeletonText lines={3} /> : unbilled.lines.length === 0 ? (
          <EmptyState compact icon="invoice" title="Nothing to bill" line={project.billing_type === 'time_materials' ? 'Log time on tasks, send it for approval, and it shows up here ready to invoice.' : 'This project is not billed by the hour.'} />
        ) : (
          <div className="table-wrap">
            <table>
              <caption className="sr-only">Approved time not yet billed, by task</caption>
              <thead><tr><th scope="col">Task</th><th scope="col" className="num">Hours</th><th scope="col" className={`num ${s.hideSm}`}>Rate</th><th scope="col" className="num">Amount</th></tr></thead>
              <tbody>
                {unbilled.lines.map((line: any) => (
                  <tr key={line.key}><td className="wrap">{line.label}</td><td className="num">{Number(line.hours)}</td><td className={`num ${s.hideSm}`}>{money(line.rate)}</td><td className="num">{money(line.amount)}</td></tr>
                ))}
                <tr><td><strong>Total</strong></td><td className="num"><strong>{Number(unbilled.hours)}</strong></td><td className={s.hideSm} /><td className="num"><strong>{money(unbilled.amount)}</strong></td></tr>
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
                <Link href={`/dashboard/accounting/invoice/${row.invoice_id || row.id}`}>{row.invoice_number || 'Invoice'}</Link>
                {row.amount !== undefined && <> · {money(row.amount)}</>}{row.status && <> · {row.status}</>}
              </li>
            ))}
          </ul>
        )}
      </div>
    </div>
  );
}

// Subtasks are normal tasks with parent_id set, one level deep. Ticking one moves it to the first
// "done" stage (the server still checks what it waits on); unticking moves it back to the first open stage.
function Subtasks({ task, tasks, stages, editable, onOpen, onChanged }: {
  task: any; tasks: any[]; stages: any[]; editable: boolean; onOpen: (id: string) => void; onChanged: () => Promise<void>;
}) {
  const { busy, run } = useSubmit();
  const [title, setTitle] = useState('');
  const doneStage = stages.find((row) => row.is_done);
  const openStage = stages.find((row) => !row.is_done) || stages[0];
  const parent = task.parent_id ? tasks.find((row) => row.id === task.parent_id) : null;
  const subs = tasks.filter((row) => row.parent_id === task.id).sort((a, b) => a.position - b.position);

  if (parent) {
    return (
      <section className={s.section}>
        <p className={s.tileNote}>Subtask of <button type="button" className="link" onClick={() => onOpen(parent.id)}>{parent.title}</button></p>
      </section>
    );
  }
  if (!editable && subs.length === 0) return null;

  const toggle = (sub: any) => run(async () => {
    const target = sub.is_done ? openStage : doneStage;
    if (!target) { toast.error('Add a stage marked as done first'); return; }
    try {
      await api.post(`/api/projects/tasks/${sub.id}/move`, { stage_id: target.id });
      await onChanged();
    } catch (err: any) {
      toast.error('Could not update the subtask', { detail: err.message });
    }
  });
  const add = (event: FormEvent) => {
    event.preventDefault();
    const text = title.trim();
    if (!text) return;
    return run(async () => {
      try {
        await api.post('/api/projects/tasks', { project_id: task.project_id, parent_id: task.id, stage_id: openStage?.id, title: text });
        setTitle('');
        await onChanged();
      } catch (err: any) {
        toast.error('Could not add the subtask', { detail: err.message });
      }
    });
  };

  const done = subs.filter((row) => row.is_done).length;
  return (
    <section className={s.section}>
      <h3>Subtasks{subs.length > 0 && ` · ${done} of ${subs.length} done`}</h3>
      {subs.length > 0 && !task.is_done && done < subs.length && (
        <p className={s.tileNote}>{subs.length - done} still open. You can finish this task anyway.</p>
      )}
      <div className={s.checklist}>
        {subs.map((sub) => (
          <div key={sub.id} className={s.checkItem}>
            <input type="checkbox" aria-label={`Done: ${sub.title}`} checked={!!sub.is_done} disabled={!editable || busy} onChange={() => toggle(sub)} />
            <button type="button" className={`link ${sub.is_done ? s.done : ''}`} style={{ flex: 1, textAlign: 'left' }} onClick={() => onOpen(sub.id)}>{sub.title}</button>
            {sub.due_date && <span className={s.tileNote}>{formatDate(sub.due_date)}</span>}
          </div>
        ))}
        {editable && (
          <form onSubmit={add} style={{ display: 'flex', gap: 'var(--s-2)' }}>
            <input aria-label="New subtask" placeholder="Add a subtask" maxLength={300} value={title} onChange={(e) => setTitle(e.target.value)} style={{ flex: 1 }} />
            <button disabled={busy || !title.trim()} aria-busy={busy || undefined}>{busy ? 'Adding…' : 'Add'}</button>
          </form>
        )}
      </div>
    </section>
  );
}
