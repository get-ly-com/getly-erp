import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { BILLING_LABELS, PRIORITY_LABELS } from '@/components/ProjectForms';
import ProjectsNav from '@/components/ProjectsNav';
import { RepeatFields, repeatForm, toRule } from '@/components/RepeatTask';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/projects.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Project templates and copies (migration 894). A template holds stages, milestones, tasks (with a role
// instead of a person, day offsets instead of dates, checklists and repeat rules) and budget lines.
// Start a project from one, copy an existing project, or save a project as a template.
// Onboarding plans keep their own templates in Customer onboarding.

type Person = { user_id: string; name: string; is_me: boolean };
type ProjectRow = { id: string; number: string; name: string; status: string; kind: string | null; start_date: string | null; end_date: string | null; task_count: number };
type Template = {
  id: string; name: string; description: string | null; billing_type: string; hourly_rate: number | null; fixed_price: number | null;
  budget_hours: number | null; budget_amount: number | null; duration_days: number | null; archived: boolean; uses: number;
  last_used_at: string | null; stage_count: number; milestone_count: number; task_count: number; budget_line_count: number;
  repeating_count: number; roles: string[]; estimated_hours: number | null; source_project_name: string | null;
  created_by_name: string | null; can_edit: boolean;
};
type ListData = { templates: Template[]; projects: ProjectRow[]; people: Person[]; can_create: boolean; is_manager: boolean };

export default function TemplatesPage() {
  return <AppShell><TemplatesApp /></AppShell>;
}

const plural = (n: number, word: string) => `${n} ${word}${n === 1 ? '' : 's'}`;
const addDays = (iso: string, days: number) => {
  const d = new Date(`${iso}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + days);
  return d.toISOString().slice(0, 10);
};

function TemplatesApp() {
  const router = useRouter();
  const canEdit = useAccount()?.canEdit;
  const [data, setData] = useState<ListData | null>(null);
  const [error, setError] = useState('');
  const [showArchived, setShowArchived] = useState(false);
  const [using, setUsing] = useState<Template | null>(null);
  const [editing, setEditing] = useState<string | 'new' | null>(null);
  const [copying, setCopying] = useState<string | null>(null);
  const [saving, setSaving] = useState<string | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try { setData(await rpc<ListData>('projects', 'template_list')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  // Deep links from a project page: ?copy=<id> or ?save=<id>
  useEffect(() => {
    if (typeof router.query.copy === 'string') setCopying(router.query.copy);
    if (typeof router.query.save === 'string') setSaving(router.query.save);
  }, [router.query.copy, router.query.save]);
  const clearQuery = () => { if (router.query.copy || router.query.save) router.replace('/dashboard/projects/templates', undefined, { shallow: true }); };

  const allowed = canEdit && data?.can_create;
  const shown = (data?.templates || []).filter((t) => showArchived || !t.archived);
  const archivedCount = (data?.templates || []).filter((t) => t.archived).length;

  const toggleArchive = (t: Template) => run(async () => {
    try {
      await rpc('projects', 'template_save', { p_id: t.id, p_data: { archived: !t.archived } });
      toast.success(t.archived ? 'Template restored' : 'Template archived', { detail: t.name });
      await load();
    } catch (err: any) { setError(err.message); }
  });
  const remove = async (t: Template) => {
    if (!(await confirmDialog(`Delete the template "${t.name}"? Projects made from it keep their tasks. This can’t be undone.`))) return;
    return run(async () => {
      try {
        await rpc('projects', 'template_delete', { p_id: t.id });
        toast.success('Template deleted', { detail: t.name });
        await load();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Project templates</h1>
          <p className="muted">Start the same kind of job the same way every time: stages, milestones, tasks with checklists and budgets, ready to go.</p>
        </div>
        {allowed && (
          <div style={{ display: 'flex', gap: 'var(--s-2)', flexWrap: 'wrap' }}>
            <button type="button" onClick={() => setCopying('')}><Icon name="copy" size={15} /> Copy a project</button>
            <button type="button" onClick={() => setSaving('')}>Save a project as a template</button>
            <button type="button" className="primary" onClick={() => setEditing('new')}><Icon name="plus" size={16} /> New template</button>
          </div>
        )}
      </div>

      <ErrorNotice message={error} onRetry={load} />

      {!data ? (error ? null : <SkeletonTable rows={4} columns={5} />) : data.templates.length === 0 ? (
        <div className="card">
          <EmptyState icon="projects" title="No project templates yet"
            line="Save a project you have run well as a template, or build one from scratch. Customer onboarding plans have their own templates in CRM."
            action={allowed ? { label: 'New template', onClick: () => setEditing('new') } : undefined}
            secondary={allowed && data.projects.length ? { label: 'Save a project as a template', onClick: () => setSaving('') } : undefined} />
        </div>
      ) : (
        <>
          {archivedCount > 0 && (
            <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
              <input type="checkbox" checked={showArchived} onChange={(e) => setShowArchived(e.target.checked)} /> Show {plural(archivedCount, 'archived template')}
            </label>
          )}
          <div className="card table-wrap">
            <table>
              <thead>
                <tr><th scope="col">Template</th><th scope="col" className={s.hideSm}>Plan</th><th scope="col" className={s.hideSm}>Roles</th><th scope="col" className={s.hideSm}>Used</th><th scope="col"><span className="sr-only">Actions</span></th></tr>
              </thead>
              <tbody>
                {shown.map((t) => (
                  <tr key={t.id}>
                    <td className="wrap">
                      <div className={s.projectName}>
                        <strong>{t.name}</strong>{t.archived && <span className="badge closed" style={{ marginLeft: 6 }}>Archived</span>}
                        <span className={s.projectNumber}>
                          {BILLING_LABELS[t.billing_type]}{t.fixed_price ? ` · ${money(t.fixed_price)}` : t.hourly_rate ? ` · ${money(t.hourly_rate)}/h` : ''}
                          {t.source_project_name ? ` · from ${t.source_project_name}` : ''}
                        </span>
                      </div>
                    </td>
                    <td className={`wrap ${s.hideSm}`}>
                      {plural(t.task_count, 'task')}, {plural(t.milestone_count, 'milestone')}
                      {t.duration_days ? `, ${plural(t.duration_days, 'day')}` : ''}
                      {t.repeating_count ? <span className="muted small"><br />{t.repeating_count} repeating</span> : null}
                      {t.estimated_hours || t.budget_hours ? <span className="muted small"><br />{t.estimated_hours ? `${Number(t.estimated_hours)} h estimated` : ''}{t.budget_hours ? `${t.estimated_hours ? ', ' : ''}${Number(t.budget_hours)} h budget` : ''}</span> : null}
                    </td>
                    <td className={`wrap ${s.hideSm}`}>{t.roles.length ? t.roles.join(', ') : <span className="muted">None</span>}</td>
                    <td className={s.hideSm}>{t.uses ? `${plural(t.uses, 'time')}` : <span className="muted">Not yet</span>}{t.last_used_at && <span className="muted small"><br />{formatDate(t.last_used_at.slice(0, 10))}</span>}</td>
                    <td>
                      <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', justifyContent: 'flex-end' }}>
                        {allowed && !t.archived && <button type="button" className="small primary always" onClick={() => setUsing(t)}>Start a project</button>}
                        {t.can_edit && canEdit && <button type="button" className="small always" onClick={() => setEditing(t.id)}>Edit</button>}
                        {t.can_edit && canEdit && <button type="button" className="small ghost always" disabled={busy} onClick={() => toggleArchive(t)}>{t.archived ? 'Restore' : 'Archive'}</button>}
                        {t.can_edit && canEdit && <button type="button" className="small ghost danger always" disabled={busy} onClick={() => remove(t)}>Delete</button>}
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}

      {data && using && <StartFromTemplate template={using} people={data.people} onClose={() => setUsing(null)}
        onDone={(id) => router.push(`/dashboard/projects/${id}`)} />}
      {data && copying !== null && <CopyProject projects={data.projects} people={data.people} initial={copying}
        onClose={() => { setCopying(null); clearQuery(); }} onDone={(id) => router.push(`/dashboard/projects/${id}`)} />}
      {data && saving !== null && <SaveAsTemplate projects={data.projects} initial={saving}
        onClose={() => { setSaving(null); clearQuery(); }} onDone={async (id) => { setSaving(null); clearQuery(); await load(); setEditing(id); }} />}
      {data && editing && <TemplateEditor id={editing === 'new' ? null : editing} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}

// ------------------------------------------------------------------ start from a template
function StartFromTemplate({ template, people, onClose, onDone }: { template: Template; people: Person[]; onClose: () => void; onDone: (id: string) => void }) {
  const [customers, setCustomers] = useState<any[]>([]);
  const me = people.find((p) => p.is_me)?.user_id || '';
  const [form, setForm] = useState({ name: template.name, start_date: today(), end_date: '', customer_id: '', manager_id: me });
  const [roles, setRoles] = useState<Record<string, string>>({});
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: string) => setForm((f) => ({ ...f, [key]: value }));
  useEffect(() => { api.get('/api/accounting/customers').then(setCustomers).catch(() => setCustomers([])); }, []);
  const plannedEnd = template.duration_days && form.start_date ? addDays(form.start_date, template.duration_days) : '';
  const otherRoles = template.roles.filter((r) => r.toLowerCase() !== 'project manager');

  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        const result = await rpc('projects', 'template_start', {
          p_template: template.id,
          p_data: { ...form, end_date: form.end_date || null, customer_id: form.customer_id || null, manager_id: form.manager_id || null, roles }
        });
        toast.success('Project started', { detail: `${result.number} from ${template.name}` });
        onDone(result.id);
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={`Start a project from ${template.name}`} onClose={onClose}>
      <form onSubmit={submit} className="stack">
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Project name<input required maxLength={200} value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>Start<input type="date" required value={form.start_date} onChange={(e) => set('start_date', e.target.value)} /></label>
          <label>End (optional)<input type="date" min={form.start_date} value={form.end_date} onChange={(e) => set('end_date', e.target.value)} placeholder={plannedEnd} /></label>
          <label>Customer
            <select value={form.customer_id} onChange={(e) => set('customer_id', e.target.value)}>
              <option value="">Internal project</option>
              {customers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select>
          </label>
          <label>Project manager
            <select value={form.manager_id} onChange={(e) => set('manager_id', e.target.value)}>
              {people.map((p) => <option key={p.user_id} value={p.user_id}>{p.name}{p.is_me ? ' (you)' : ''}</option>)}
            </select>
          </label>
        </div>
        <p className="muted small" style={{ margin: 0 }}>
          Dates in the template count from the start.{template.duration_days ? ` It runs ${plural(template.duration_days, 'day')}, so it ends ${plannedEnd ? formatDate(plannedEnd) : 'then'}. Pick another end date and every task moves to fit.` : ''}
        </p>
        {otherRoles.length > 0 && (
          <div className="stack" style={{ gap: 8 }}>
            <span className="stat-label">Who does each role</span>
            <div className="form-grid">
              {otherRoles.map((role) => (
                <label key={role}>{role}
                  <select value={roles[role] || ''} onChange={(e) => setRoles((r) => ({ ...r, [role]: e.target.value }))}>
                    <option value="">No one yet</option>
                    {people.map((p) => <option key={p.user_id} value={p.user_id}>{p.name}{p.is_me ? ' (you)' : ''}</option>)}
                  </select>
                </label>
              ))}
            </div>
            <p className="muted small" style={{ margin: 0 }}>Project manager tasks go to the project manager.</p>
          </div>
        )}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Starting…' : 'Start project'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// ------------------------------------------------------------------ copy a project
function CopyProject({ projects, people, initial, onClose, onDone }: { projects: ProjectRow[]; people: Person[]; initial: string; onClose: () => void; onDone: (id: string) => void }) {
  const source0 = projects.find((p) => p.id === initial);
  const [form, setForm] = useState({ project: source0?.id || '', name: source0 ? `Copy of ${source0.name}` : '', start_date: today(), end_date: '', keep_people: true });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const source = projects.find((p) => p.id === form.project);
  const length = source?.start_date && source?.end_date ? Math.round((Date.parse(source.end_date) - Date.parse(source.start_date)) / 86400000) : null;

  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        const result = await rpc('projects', 'project_copy', {
          p_project: form.project,
          p_data: { name: form.name, start_date: form.start_date, end_date: form.end_date || null, keep_people: form.keep_people }
        });
        toast.success('Project copied', { detail: `${result.number} ${form.name}` });
        onDone(result.id);
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title="Copy a project" onClose={onClose}>
      <form onSubmit={submit} className="stack">
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Project to copy
            <select required value={form.project} onChange={(e) => {
              const p = projects.find((row) => row.id === e.target.value);
              setForm((f) => ({ ...f, project: e.target.value, name: p ? `Copy of ${p.name}` : f.name }));
            }}>
              <option value="">Choose a project</option>
              {projects.map((p) => <option key={p.id} value={p.id}>{p.number} {p.name}{p.kind === 'onboarding' ? ' (onboarding)' : ''} · {plural(Number(p.task_count), 'task')}</option>)}
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>New name<input required maxLength={200} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
          <label>Start<input type="date" required value={form.start_date} onChange={(e) => setForm({ ...form, start_date: e.target.value })} /></label>
          <label>End (optional)<input type="date" min={form.start_date} value={form.end_date} onChange={(e) => setForm({ ...form, end_date: e.target.value })} /></label>
        </div>
        <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
          <input type="checkbox" checked={form.keep_people} onChange={(e) => setForm({ ...form, keep_people: e.target.checked })} />
          Keep the same people on each task and the same project manager
        </label>
        <p className="muted small" style={{ margin: 0 }}>
          Stages, milestones, tasks, checklists, waits-on links, repeats and budgets come across. Dates move with the start{length ? ` (the original ran ${plural(length, 'day')})` : ''}.
          Time, comments, files and invoices stay with the original. Done tasks start again as open.
        </p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || !form.project} aria-busy={busy || undefined}>{busy ? 'Copying…' : 'Copy project'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// ------------------------------------------------------------------ save a project as a template
function SaveAsTemplate({ projects, initial, onClose, onDone }: { projects: ProjectRow[]; initial: string; onClose: () => void; onDone: (id: string) => void }) {
  const source0 = projects.find((p) => p.id === initial);
  const [form, setForm] = useState({ project: source0?.id || '', name: source0 ? `${source0.name} template` : '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        const result = await rpc('projects', 'template_from_project', { p_project: form.project, p_data: { name: form.name } });
        toast.success('Template saved', { detail: `${result.name}: ${plural(result.task_count, 'task')}. Check the roles and days.` });
        onDone(result.id);
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title="Save a project as a template" onClose={onClose}>
      <form onSubmit={submit} className="stack">
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Project
            <select required value={form.project} onChange={(e) => {
              const p = projects.find((row) => row.id === e.target.value);
              setForm({ project: e.target.value, name: p ? `${p.name} template` : form.name });
            }}>
              <option value="">Choose a project</option>
              {projects.map((p) => <option key={p.id} value={p.id}>{p.number} {p.name}</option>)}
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Template name<input required maxLength={120} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
        </div>
        <p className="muted small" style={{ margin: 0 }}>
          People become roles: the project manager&apos;s tasks become &quot;Project manager&quot;, others take the person&apos;s job title or &quot;Team member&quot;.
          Dates become days from the start. You can change all of it next.
        </p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || !form.project} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save template'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// ------------------------------------------------------------------ edit a template
type Stage = { name: string; is_done: boolean };
type Mile = { key: string; name: string; day: string; amount: string };
type TaskRow = {
  key: string; title: string; description: string; stage: number; milestone: string; role: string; start_day: string; due_day: string;
  priority: string; estimated_hours: string; checklist: string; blocked_by: string[]; repeat: ReturnType<typeof repeatForm>;
  tags?: string[]; customer_visible?: boolean;
};
type Line = { kind: 'boq' | 'department'; section: string; description: string; unit: string; quantity: string; rate: string; department: string; budget: string };

const str = (v: unknown) => (v === null || v === undefined ? '' : String(v));
const numOrNull = (v: string) => (v.trim() === '' ? null : Number(v));
let seq = 0;
const newKey = (p: string) => `${p}${Date.now().toString(36)}${(seq++).toString(36)}`;

function TemplateEditor({ id, onClose, onSaved }: { id: string | null; onClose: () => void; onSaved: () => Promise<void> }) {
  const [loaded, setLoaded] = useState(!id);
  const [head, setHead] = useState({ name: '', description: '', billing_type: 'time_materials', hourly_rate: '', fixed_price: '', budget_hours: '', budget_amount: '', duration_days: '' });
  const [stages, setStages] = useState<Stage[]>([{ name: 'To do', is_done: false }, { name: 'In progress', is_done: false }, { name: 'Review', is_done: false }, { name: 'Done', is_done: true }]);
  const [miles, setMiles] = useState<Mile[]>([]);
  const [tasks, setTasks] = useState<TaskRow[]>([]);
  const [lines, setLines] = useState<Line[]>([]);
  const [open, setOpen] = useState<string | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!id) return;
    rpc('projects', 'template_get', { p_id: id }).then((t) => {
      setHead({ name: t.name, description: str(t.description), billing_type: t.billing_type, hourly_rate: str(t.hourly_rate), fixed_price: str(t.fixed_price),
        budget_hours: str(t.budget_hours), budget_amount: str(t.budget_amount), duration_days: str(t.duration_days) });
      setStages(t.stages);
      setMiles(t.milestones.map((m: any) => ({ key: m.key, name: m.name, day: str(m.day), amount: str(m.amount) })));
      setTasks(t.tasks.map((k: any) => ({
        key: k.key, title: k.title, description: str(k.description), stage: Number(k.stage || 0), milestone: str(k.milestone), role: str(k.role),
        start_day: str(k.start_day), due_day: str(k.due_day), priority: k.priority || 'normal', estimated_hours: str(k.estimated_hours),
        checklist: (k.checklist || []).map((c: any) => c.text).join('\n'), blocked_by: k.blocked_by || [], repeat: repeatForm(k.recurrence, null),
        tags: k.tags, customer_visible: k.customer_visible
      })));
      setLines(t.budget_lines.map((l: any) => ({ kind: l.kind, section: str(l.section), description: str(l.description), unit: str(l.unit), quantity: str(l.quantity),
        rate: str(l.rate), department: str(l.department), budget: str(l.budget) })));
      setLoaded(true);
    }).catch((err) => setError(err.message));
  }, [id]);

  const roles = useMemo(() => Array.from(new Set(tasks.map((k) => k.role.trim()).filter(Boolean))).sort(), [tasks]);
  const setTask = (key: string, patch: Partial<TaskRow>) => setTasks((all) => all.map((k) => (k.key === key ? { ...k, ...patch } : k)));
  const addTask = () => {
    const key = newKey('t');
    setTasks((all) => [...all, { key, title: '', description: '', stage: 0, milestone: '', role: '', start_day: '', due_day: '', priority: 'normal', estimated_hours: '', checklist: '', blocked_by: [], repeat: repeatForm(null, null) }]);
    setOpen(key);
  };
  const removeTask = (key: string) => setTasks((all) => all.filter((k) => k.key !== key).map((k) => ({ ...k, blocked_by: k.blocked_by.filter((b) => b !== key) })));
  const removeStage = (i: number) => {
    setStages((all) => all.filter((_, n) => n !== i));
    setTasks((all) => all.map((k) => ({ ...k, stage: k.stage === i ? 0 : k.stage > i ? k.stage - 1 : k.stage })));
  };

  const save = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        const body = {
          name: head.name, description: head.description || null, billing_type: head.billing_type,
          hourly_rate: numOrNull(head.hourly_rate), fixed_price: numOrNull(head.fixed_price), budget_hours: numOrNull(head.budget_hours),
          budget_amount: numOrNull(head.budget_amount), duration_days: numOrNull(head.duration_days),
          stages,
          milestones: miles.map((m) => ({ key: m.key, name: m.name, day: numOrNull(m.day), amount: numOrNull(m.amount) })),
          tasks: tasks.map((k) => ({
            key: k.key, title: k.title, description: k.description || null, stage: k.stage, milestone: k.milestone || null, role: k.role || null,
            start_day: numOrNull(k.start_day), due_day: numOrNull(k.due_day), priority: k.priority, estimated_hours: numOrNull(k.estimated_hours),
            checklist: k.checklist.split('\n').map((x) => x.trim()).filter(Boolean), blocked_by: k.blocked_by, recurrence: toRule(k.repeat),
            tags: k.tags, customer_visible: k.customer_visible
          })),
          budget_lines: lines.map((l) => (l.kind === 'department'
            ? { kind: 'department', department: l.department, budget: numOrNull(l.budget) }
            : { kind: 'boq', section: l.section || null, description: l.description, unit: l.unit || null, quantity: numOrNull(l.quantity), rate: numOrNull(l.rate) }))
        };
        const result = await rpc('projects', 'template_save', { p_id: id, p_data: body });
        toast.success(id ? 'Template saved' : 'Template added', { detail: `${result.name}: ${plural(result.task_count, 'task')}` });
        await onSaved();
        onClose();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Drawer open title={id ? 'Edit template' : 'New template'} subtitle={head.name || undefined} onClose={onClose} width={760}
      footer={loaded ? (
        <div className="form-actions" style={{ margin: 0 }}>
          <button className="primary" form="template-form" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save template'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      ) : undefined}>
      {!loaded ? (error ? <ErrorNotice message={error} /> : <SkeletonTable rows={4} columns={3} />) : (
        <form id="template-form" onSubmit={save} className="stack">
          <div className="form-grid">
            <label style={{ gridColumn: '1 / -1' }}>Name<input required maxLength={120} value={head.name} onChange={(e) => setHead({ ...head, name: e.target.value })} /></label>
            <label style={{ gridColumn: '1 / -1' }}>Description<textarea rows={2} maxLength={5000} value={head.description} onChange={(e) => setHead({ ...head, description: e.target.value })} /></label>
            <label>Billing
              <select value={head.billing_type} onChange={(e) => setHead({ ...head, billing_type: e.target.value })}>
                {Object.entries(BILLING_LABELS).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
              </select>
            </label>
            {head.billing_type === 'fixed'
              ? <label>Fixed price<input type="number" min="0" step="0.01" value={head.fixed_price} onChange={(e) => setHead({ ...head, fixed_price: e.target.value })} /></label>
              : <label>Hourly rate<input type="number" min="0" step="0.01" value={head.hourly_rate} onChange={(e) => setHead({ ...head, hourly_rate: e.target.value })} /></label>}
            <label>Hour budget<input type="number" min="0" step="0.5" value={head.budget_hours} onChange={(e) => setHead({ ...head, budget_hours: e.target.value })} /></label>
            <label>Money budget<input type="number" min="0" step="0.01" value={head.budget_amount} onChange={(e) => setHead({ ...head, budget_amount: e.target.value })} /></label>
            <label>Length in days<input type="number" min="1" max="3650" value={head.duration_days} onChange={(e) => setHead({ ...head, duration_days: e.target.value })} placeholder="Optional" /></label>
          </div>

          <section className={s.section}>
            <h3>Stages</h3>
            {stages.map((st, i) => (
              <div key={i} style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
                <input aria-label={`Stage ${i + 1} name`} required maxLength={60} value={st.name} style={{ flex: 1, minWidth: 140 }}
                  onChange={(e) => setStages((all) => all.map((x, n) => (n === i ? { ...x, name: e.target.value } : x)))} />
                <label style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
                  <input type="checkbox" checked={st.is_done} onChange={(e) => setStages((all) => all.map((x, n) => (n === i ? { ...x, is_done: e.target.checked } : x)))} /> Counts as done
                </label>
                {stages.length > 1 && <button type="button" className={s.iconButton} aria-label={`Remove stage ${st.name}`} onClick={() => removeStage(i)}><Icon name="x" size={14} /></button>}
              </div>
            ))}
            {stages.length < 12 && <div><button type="button" className="small" onClick={() => setStages([...stages, { name: '', is_done: false }])}>Add stage</button></div>}
          </section>

          <section className={s.section}>
            <h3>Milestones</h3>
            {miles.length === 0 && <p className="muted small" style={{ margin: 0 }}>None. Add one for each point you bill or report on.</p>}
            {miles.map((m) => (
              <div key={m.key} style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
                <input aria-label="Milestone name" required maxLength={200} placeholder="Name" value={m.name} style={{ flex: 2, minWidth: 140 }}
                  onChange={(e) => setMiles((all) => all.map((x) => (x.key === m.key ? { ...x, name: e.target.value } : x)))} />
                <input aria-label="Day from start" type="number" placeholder="Day" value={m.day} style={{ width: 90 }}
                  onChange={(e) => setMiles((all) => all.map((x) => (x.key === m.key ? { ...x, day: e.target.value } : x)))} />
                <input aria-label="Amount to bill" type="number" min="0" step="0.01" placeholder="Amount" value={m.amount} style={{ width: 120 }}
                  onChange={(e) => setMiles((all) => all.map((x) => (x.key === m.key ? { ...x, amount: e.target.value } : x)))} />
                <button type="button" className={s.iconButton} aria-label={`Remove milestone ${m.name}`}
                  onClick={() => { setMiles((all) => all.filter((x) => x.key !== m.key)); setTasks((all) => all.map((k) => (k.milestone === m.key ? { ...k, milestone: '' } : k))); }}>
                  <Icon name="x" size={14} />
                </button>
              </div>
            ))}
            <div><button type="button" className="small" onClick={() => setMiles([...miles, { key: newKey('m'), name: '', day: '', amount: '' }])}>Add milestone</button></div>
          </section>

          <section className={s.section}>
            <h3>Tasks <span className="muted small">{tasks.length}{roles.length ? ` · roles: ${roles.join(', ')}` : ''}</span></h3>
            <p className="muted small" style={{ margin: 0 }}>Days count from the project start, day 0. A role is filled with a person when a project starts.</p>
            {tasks.map((k, i) => {
              const expanded = open === k.key;
              return (
                <div key={k.key} className="card" style={{ padding: 'var(--s-3)', display: 'grid', gap: 8 }}>
                  <div style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
                    <span className="muted small">{i + 1}</span>
                    <input aria-label="Task title" required maxLength={300} placeholder="Task title" value={k.title} style={{ flex: 3, minWidth: 160 }} onChange={(e) => setTask(k.key, { title: e.target.value })} />
                    <input aria-label="Role" list="template-roles" maxLength={60} placeholder="Role" value={k.role} style={{ flex: 1, minWidth: 110 }} onChange={(e) => setTask(k.key, { role: e.target.value })} />
                    <input aria-label="Due day" type="number" placeholder="Due day" value={k.due_day} style={{ width: 90 }} onChange={(e) => setTask(k.key, { due_day: e.target.value })} />
                    <button type="button" className="small ghost always" aria-expanded={expanded} onClick={() => setOpen(expanded ? null : k.key)}>{expanded ? 'Less' : 'More'}</button>
                    <button type="button" className={s.iconButton} aria-label={`Remove task ${k.title}`} onClick={() => removeTask(k.key)}><Icon name="x" size={14} /></button>
                  </div>
                  {!expanded && (k.checklist || k.repeat.freq || k.blocked_by.length > 0) && (
                    <span className="muted small">
                      {[k.checklist && `${k.checklist.split('\n').filter((x) => x.trim()).length} checklist items`, k.repeat.freq && `repeats ${k.repeat.freq}`, k.blocked_by.length && `waits on ${k.blocked_by.length}`].filter(Boolean).join(' · ')}
                    </span>
                  )}
                  {expanded && (
                    <div className="stack" style={{ gap: 10 }}>
                      <div className="form-grid">
                        <label>Stage
                          <select value={k.stage} onChange={(e) => setTask(k.key, { stage: Number(e.target.value) })}>
                            {stages.map((st, n) => <option key={n} value={n}>{st.name || `Stage ${n + 1}`}</option>)}
                          </select>
                        </label>
                        <label>Milestone
                          <select value={k.milestone} onChange={(e) => setTask(k.key, { milestone: e.target.value })}>
                            <option value="">None</option>
                            {miles.map((m) => <option key={m.key} value={m.key}>{m.name || 'Unnamed'}</option>)}
                          </select>
                        </label>
                        <label>Start day<input type="number" value={k.start_day} onChange={(e) => setTask(k.key, { start_day: e.target.value })} /></label>
                        <label>Priority
                          <select value={k.priority} onChange={(e) => setTask(k.key, { priority: e.target.value })}>
                            {Object.entries(PRIORITY_LABELS).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
                          </select>
                        </label>
                        <label>Estimate (hours)<input type="number" min="0" step="0.25" value={k.estimated_hours} onChange={(e) => setTask(k.key, { estimated_hours: e.target.value })} /></label>
                        <label style={{ gridColumn: '1 / -1' }}>Description<textarea rows={2} maxLength={10000} value={k.description} onChange={(e) => setTask(k.key, { description: e.target.value })} /></label>
                        <label style={{ gridColumn: '1 / -1' }}>Checklist, one item a line<textarea rows={3} value={k.checklist} onChange={(e) => setTask(k.key, { checklist: e.target.value })} /></label>
                      </div>
                      {tasks.length > 1 && (
                        <div style={{ display: 'grid', gap: 6 }}>
                          <span className="stat-label">Waits on</span>
                          <div className={s.people} role="group" aria-label="Tasks this one waits on">
                            {tasks.filter((x) => x.key !== k.key).map((x) => (
                              <button key={x.key} type="button" className={s.personChip} aria-pressed={k.blocked_by.includes(x.key)}
                                onClick={() => setTask(k.key, { blocked_by: k.blocked_by.includes(x.key) ? k.blocked_by.filter((b) => b !== x.key) : [...k.blocked_by, x.key] })}>
                                {x.title || 'Untitled'}
                              </button>
                            ))}
                          </div>
                        </div>
                      )}
                      <RepeatFields form={k.repeat} allowUntil={false} onChange={(next) => setTask(k.key, { repeat: next })} />
                    </div>
                  )}
                </div>
              );
            })}
            <datalist id="template-roles">
              {Array.from(new Set(['Project manager', ...roles])).map((r) => <option key={r} value={r} />)}
            </datalist>
            {tasks.length < 500 && <div><button type="button" className="small" onClick={addTask}>Add task</button></div>}
          </section>

          <section className={s.section}>
            <h3>Budget lines</h3>
            {lines.length === 0 && <p className="muted small" style={{ margin: 0 }}>None. Add priced lines (bill of quantities) or a budget per department.</p>}
            {lines.map((l, i) => {
              const patch = (p: Partial<Line>) => setLines((all) => all.map((x, n) => (n === i ? { ...x, ...p } : x)));
              return (
                <div key={i} style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
                  <select aria-label="Kind of line" value={l.kind} onChange={(e) => patch({ kind: e.target.value as Line['kind'] })} style={{ width: 140 }}>
                    <option value="boq">Priced line</option>
                    <option value="department">Department</option>
                  </select>
                  {l.kind === 'boq' ? (
                    <>
                      <input aria-label="Section" placeholder="Section" maxLength={120} value={l.section} style={{ width: 120 }} onChange={(e) => patch({ section: e.target.value })} />
                      <input aria-label="Description" required placeholder="Description" maxLength={500} value={l.description} style={{ flex: 2, minWidth: 140 }} onChange={(e) => patch({ description: e.target.value })} />
                      <input aria-label="Unit" placeholder="Unit" maxLength={20} value={l.unit} style={{ width: 70 }} onChange={(e) => patch({ unit: e.target.value })} />
                      <input aria-label="Quantity" type="number" min="0" step="any" placeholder="Qty" value={l.quantity} style={{ width: 80 }} onChange={(e) => patch({ quantity: e.target.value })} />
                      <input aria-label="Rate" type="number" min="0" step="0.01" placeholder="Rate" value={l.rate} style={{ width: 100 }} onChange={(e) => patch({ rate: e.target.value })} />
                    </>
                  ) : (
                    <>
                      <input aria-label="Department" required placeholder="Department" maxLength={120} value={l.department} style={{ flex: 2, minWidth: 140 }} onChange={(e) => patch({ department: e.target.value })} />
                      <input aria-label="Budget" type="number" min="0" step="0.01" placeholder="Budget" value={l.budget} style={{ width: 120 }} onChange={(e) => patch({ budget: e.target.value })} />
                    </>
                  )}
                  <button type="button" className={s.iconButton} aria-label="Remove budget line" onClick={() => setLines((all) => all.filter((_, n) => n !== i))}><Icon name="x" size={14} /></button>
                </div>
              );
            })}
            <div><button type="button" className="small" onClick={() => setLines([...lines, { kind: 'boq', section: '', description: '', unit: '', quantity: '1', rate: '', department: '', budget: '' }])}>Add budget line</button></div>
          </section>

          <ErrorNotice message={error} />
          <p className="muted small" style={{ margin: 0 }}>Onboarding plans use their own templates in <Link href="/dashboard/crm/onboarding">Customer onboarding</Link>.</p>
        </form>
      )}
    </Drawer>
  );
}
