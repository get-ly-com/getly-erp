import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Task automation rules (migration 920): when something happens to a task, do up to five things.
// Same design as the CRM automations (crm.save_automation), applied to project tasks.
export default function TaskAutomations() {
  return <AppShell><AutomationsApp /></AppShell>;
}

const EVENTS: Record<string, string> = {
  task_created: 'A task is created',
  task_stage: 'A task moves to a stage',
  task_completed: 'A task is completed',
  task_due_soon: 'A task is due soon',
  task_overdue: 'A task is overdue'
};
const ACTIONS: Record<string, string> = {
  assign: 'Assign the task', notify: 'Send an alert', priority: 'Set the priority', tag: 'Add a tag', move: 'Move to a stage', follow_up: 'Create a follow-up task'
};
const PRIORITIES: Record<string, string> = { low: 'Low', normal: 'Normal', high: 'High', urgent: 'Urgent' };
const WHO: Record<string, string> = { assignees: 'The people on the task', project_manager: 'The project manager', creator: 'Whoever made the task', managers: 'Owners and admins' };

type Action = { type: string; to?: string; message?: string; value?: string; stage?: string; title?: string; due_days?: number | string };

function whoLabel(to: string | undefined, people: any[]) {
  if (!to) return '';
  return WHO[to] || people.find((p) => p.user_id === to)?.name || 'a team member';
}

function describe(rule: any, people: any[]) {
  const when = rule.event === 'task_stage' ? `A task moves to "${rule.stage_name}"`
    : rule.event === 'task_due_soon' ? (rule.days ? `A task is due within ${rule.days} day${rule.days === 1 ? '' : 's'}` : 'A task is due today')
    : rule.event === 'task_overdue' ? (rule.days ? `A task is ${rule.days} day${rule.days === 1 ? '' : 's'} past its due date` : 'A task passes its due date')
    : EVENTS[rule.event];
  const only = [rule.only_tag && `tagged "${rule.only_tag}"`, rule.only_priority && `${PRIORITIES[rule.only_priority].toLowerCase()} priority`].filter(Boolean).join(', ');
  const then = (rule.actions || []).map((a: Action) => {
    if (a.type === 'assign') return `assign to ${whoLabel(a.to, people).toLowerCase()}`;
    if (a.type === 'notify') return `alert ${whoLabel(a.to, people).toLowerCase()}`;
    if (a.type === 'priority') return `set priority to ${(PRIORITIES[a.value || ''] || '').toLowerCase()}`;
    if (a.type === 'tag') return `tag "${a.value}"`;
    if (a.type === 'move') return `move to "${a.stage}"`;
    if (a.type === 'follow_up') return `make "${a.title}" due in ${a.due_days} day${Number(a.due_days) === 1 ? '' : 's'}`;
    return a.type;
  }).join(', then ');
  return { when: only ? `${when} (${only})` : when, then };
}

function AutomationsApp() {
  const [data, setData] = useState<any>(null);
  const [people, setPeople] = useState<any[]>([]);
  const [editing, setEditing] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try { setData(await rpc('projects', 'task_rules_list')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => {
    load();
    rpc('projects', 'people_list').then((list: any[]) => setPeople(list || [])).catch(() => setPeople([]));
  }, []);

  const rules: any[] = data?.rules || [];
  const canCreate = !!data && (data.can_manage_all || (data.projects || []).some((p: any) => p.can_manage));

  const toggle = (rule: any) => run(async () => {
    try {
      await rpc('projects', 'task_rule_set_enabled', { p_id: rule.id, p_enabled: !rule.enabled });
      toast.success(rule.enabled ? 'Rule paused' : 'Rule turned on');
      await load();
    } catch (err: any) { toast.error(err.message); }
  });
  const remove = async (rule: any) => {
    if (!(await confirmDialog(`Delete the rule "${rule.name}"? Tasks it already changed stay as they are.`))) return;
    run(async () => {
      try { await rpc('projects', 'task_rule_delete', { p_id: rule.id }); toast.success('Rule deleted'); await load(); } catch (err: any) { toast.error(err.message); }
    });
  };
  const runNow = () => run(async () => {
    try {
      const res: any = await rpc('projects', 'task_rules_run_now');
      toast.success(res.ran ? `Ran on ${res.ran} task${res.ran === 1 ? '' : 's'}` : 'Nothing is due for these rules right now');
      await load();
    } catch (err: any) { toast.error(err.message); }
  });

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Task automations</h1>
          <p className="muted">Rules that act on project tasks for you: assign, alert, tag, move or add a follow-up when a task is created, moves stage, is completed or runs late.</p>
        </div>
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
          {data?.can_manage_all && rules.some((r) => ['task_due_soon', 'task_overdue'].includes(r.event)) &&
            <button type="button" disabled={busy} onClick={runNow}>Check due dates now</button>}
          {canCreate && <button type="button" className="primary" onClick={() => setEditing({ event: 'task_created', actions: [{ type: 'notify', to: 'project_manager', message: '' }] })}>New rule</button>}
        </div>
      </div>
      <ErrorNotice message={error} onRetry={load} />
      {!data ? (error ? null : <SkeletonTable rows={4} columns={4} />) : (
        <>
          {rules.length === 0 ? (
            <div className="card"><EmptyState icon="projects" title="No task rules yet"
              line={canCreate ? 'For example: when a task moves to Review, alert the project manager. Due-date rules are checked every morning.'
                : 'Owners, admins and project managers can set up rules here.'} /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Rule</th><th>When</th><th>Then</th><th>Runs</th><th /></tr></thead>
                <tbody>
                  {rules.map((r) => {
                    const d = describe(r, people);
                    return (
                      <tr key={r.id} style={{ opacity: r.enabled ? 1 : 0.6 }}>
                        <td><b>{r.name}</b><div className="muted small">{r.project_id ? `${r.project_number} ${r.project_name}` : 'Every project'}</div>
                          {!r.enabled && <span className="badge">Paused</span>}</td>
                        <td className="small">{d.when}</td>
                        <td className="small">{d.then}</td>
                        <td className="small" style={{ whiteSpace: 'nowrap' }}>{r.run_count}{r.last_run_at && <div className="muted">Last {formatDate(r.last_run_at)}</div>}
                          {r.failed_recent > 0 && <span className="badge bad">{r.failed_recent} failed this week</span>}</td>
                        <td style={{ whiteSpace: 'nowrap', textAlign: 'right' }}>
                          {r.can_manage && <>
                            <button type="button" disabled={busy} onClick={() => toggle(r)}>{r.enabled ? 'Pause' : 'Turn on'}</button>{' '}
                            <button type="button" onClick={() => setEditing(r)}>Edit</button>{' '}
                            <button type="button" disabled={busy} onClick={() => remove(r)}>Delete</button>
                          </>}
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}

          {(data.runs || []).length > 0 && (
            <div className="card">
              <h3 style={{ marginTop: 0 }}>Recent runs</h3>
              <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
                {data.runs.map((x: any) => (
                  <li key={x.id}>
                    <b>{x.rule_name}</b> on <a href={`/dashboard/projects/${x.project_id}`}>{x.project_number} {x.task_title}</a>, {formatDate(x.at)}
                    {x.status === 'failed' ? <span className="badge bad" style={{ marginLeft: 6 }}>Failed</span> : null}
                    {x.detail && <span className="muted">: {x.detail}</span>}
                  </li>
                ))}
              </ul>
            </div>
          )}
        </>
      )}
      {editing && data && <RuleForm rule={editing} data={data} people={people} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}

function RuleForm({ rule, data, people, onClose, onSaved }: { rule: any; data: any; people: any[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({
    name: rule.name || '', project: rule.project_id || (data.can_manage_all ? '' : (data.projects.find((p: any) => p.can_manage)?.id || '')),
    event: rule.event || 'task_created', stage: rule.stage_name || '', days: rule.days ?? 1, tag: rule.only_tag || '', priority: rule.only_priority || ''
  });
  const [actions, setActions] = useState<Action[]>(rule.actions?.length ? rule.actions.map((a: Action) => ({ ...a })) : [{ type: 'notify', to: 'project_manager', message: '' }]);
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const setAction = (i: number, patch: Partial<Action>) => setActions(actions.map((a, n) => (n === i ? { ...a, ...patch } : a)));
  const projectChoices = (data.projects || []).filter((p: any) => p.can_manage || p.id === rule.project_id);
  const stageNames: string[] = data.stage_names || [];
  const editors = people.filter((p) => p.role !== 'viewer');

  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'task_rule_save', {
          p_id: rule.id || null,
          p_data: {
            name: form.name, project_id: form.project || null, event: form.event, stage_name: form.stage,
            days: ['task_due_soon', 'task_overdue'].includes(form.event) ? Number(form.days) : null,
            only_tag: form.tag, only_priority: form.priority || null,
            actions: actions.map((a) => ({ ...a, due_days: a.type === 'follow_up' ? Number(a.due_days ?? 0) : undefined }))
          }
        });
        toast.success('Rule saved');
        onClose();
        await onSaved();
      } catch (err: any) { toast.error(err.message); }
    });
  };

  const personSelect = (a: Action, i: number, options: string[], allowViewers: boolean) => (
    <select value={a.to || ''} onChange={(e) => setAction(i, { to: e.target.value })} aria-label="Who" required>
      <option value="">Choose who</option>
      {options.map((o) => <option key={o} value={o}>{WHO[o]}</option>)}
      <optgroup label="Someone on the team">
        {(allowViewers ? people : editors).map((p) => <option key={p.user_id} value={p.user_id}>{p.name || p.email}</option>)}
      </optgroup>
    </select>
  );

  return (
    <Modal title={rule.id ? 'Edit rule' : 'New task rule'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <label>Rule name<input value={form.name} onChange={set('name')} required maxLength={80} placeholder="Tell the PM when work is ready for review" /></label>
        <label>Applies to<select value={form.project} onChange={set('project')}>
          {data.can_manage_all && <option value="">Every project</option>}
          {projectChoices.map((p: any) => <option key={p.id} value={p.id}>{p.number} {p.name}</option>)}
        </select></label>
        <div className="form-grid">
          <label>When<select value={form.event} onChange={set('event')}>
            {Object.entries(EVENTS).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
          </select></label>
          {form.event === 'task_stage' && (
            <label>Stage name<input value={form.stage} onChange={set('stage')} required maxLength={80} list="rule-stage-names" placeholder="Review" /></label>
          )}
          {['task_due_soon', 'task_overdue'].includes(form.event) && (
            <label>{form.event === 'task_due_soon' ? 'Days before the due date' : 'Days after the due date'}
              <input type="number" min={0} max={365} value={form.days} onChange={set('days')} required /></label>
          )}
          <label>Only tasks tagged<input value={form.tag} onChange={set('tag')} maxLength={40} placeholder="Any tag" /></label>
          <label>Only priority<select value={form.priority} onChange={set('priority')}>
            <option value="">Any priority</option>
            {Object.entries(PRIORITIES).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
          </select></label>
        </div>
        <datalist id="rule-stage-names">{stageNames.map((n) => <option key={n} value={n} />)}</datalist>
        {form.event === 'task_stage' && <p className="muted small" style={{ margin: 0 }}>Stages are matched by name on each project, so "Review" works on every project that has a Review stage.</p>}
        {['task_due_soon', 'task_overdue'].includes(form.event) && <p className="muted small" style={{ margin: 0 }}>Checked every morning. A rule runs once per task and due date; moving the due date arms it again.</p>}

        <fieldset style={{ border: 0, padding: 0, margin: 0 }} className="stack">
          <legend className="small"><b>Then</b></legend>
          {actions.map((a, i) => (
            <div key={i} className="card" style={{ padding: 12, display: 'grid', gap: 8 }}>
              <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
                <select value={a.type} aria-label="Action" onChange={(e) => setAction(i, { type: e.target.value, to: e.target.value === 'assign' ? 'creator' : e.target.value === 'follow_up' ? 'assignees' : e.target.value === 'notify' ? 'project_manager' : undefined })}>
                  {Object.entries(ACTIONS).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
                </select>
                {actions.length > 1 && <button type="button" className="link" style={{ marginLeft: 'auto' }} onClick={() => setActions(actions.filter((_, n) => n !== i))}>Remove</button>}
              </div>
              {a.type === 'assign' && personSelect(a, i, ['project_manager', 'creator'], false)}
              {a.type === 'notify' && <>
                {personSelect(a, i, ['assignees', 'project_manager', 'creator', 'managers'], true)}
                <input value={a.message || ''} onChange={(e) => setAction(i, { message: e.target.value })} maxLength={200} required placeholder="What the alert says" aria-label="Alert message" />
              </>}
              {a.type === 'priority' && (
                <select value={a.value || ''} onChange={(e) => setAction(i, { value: e.target.value })} required aria-label="Priority">
                  <option value="">Choose a priority</option>
                  {Object.entries(PRIORITIES).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
                </select>
              )}
              {a.type === 'tag' && <input value={a.value || ''} onChange={(e) => setAction(i, { value: e.target.value })} maxLength={40} required placeholder="needs-review" aria-label="Tag" />}
              {a.type === 'move' && <input value={a.stage || ''} onChange={(e) => setAction(i, { stage: e.target.value })} maxLength={80} required list="rule-stage-names" placeholder="In progress" aria-label="Stage name" />}
              {a.type === 'follow_up' && <>
                <input value={a.title || ''} onChange={(e) => setAction(i, { title: e.target.value })} maxLength={300} required placeholder="Send the client an update" aria-label="Follow-up task" />
                <div className="form-grid">
                  <label className="small">Due in days<input type="number" min={0} max={365} value={a.due_days ?? 0} onChange={(e) => setAction(i, { due_days: e.target.value })} required /></label>
                  <label className="small">For{personSelect(a, i, ['assignees', 'project_manager', 'creator'], false)}</label>
                </div>
              </>}
            </div>
          ))}
          {actions.length < 5 && <button type="button" onClick={() => setActions([...actions, { type: 'tag', value: '' }])}>Add another action</button>}
        </fieldset>
        <p className="muted small" style={{ margin: 0 }}>Changes a rule makes do not start other rules. If a rule fails, the task still saves and the failure shows under recent runs.</p>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Save rule</button>
        </div>
      </form>
    </Modal>
  );
}
