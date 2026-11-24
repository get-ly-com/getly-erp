import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { GovPage, ListFilter, Loading, Person, PersonSelect, Pill, Stat, Tabs, confirmDelete, day, dueText, hasText, num, openRow, todayIso, useRpc } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

export default function Continuity() {
  return <AppShell><ContinuityApp /></AppShell>;
}

type Plan = {
  id: string; name: string; scope_type: 'process' | 'site'; scope_name: string; owner_id: string | null; owner: string | null;
  rto_hours: number | null; rpo_hours: number | null; dependencies: string; plan_text: string; status: 'draft' | 'active' | 'retired';
  review_on: string | null; last_reviewed_on: string | null; updated_at: string; last_exercise_on: string | null; exercises: number;
};
type Action = { id: string; action: string; owner_id: string | null; owner: string | null; due_on: string | null; status: 'open' | 'done'; done_on: string | null };
type Exercise = {
  id: string; plan_id: string | null; plan: string | null; exercise_type: string; title: string; held_on: string; site: string;
  participants: number | null; duration_minutes: number | null; target_minutes: number | null; target_met: boolean | null;
  findings: string; status: 'planned' | 'completed' | 'cancelled'; updated_at: string; actions: Action[];
};
type Data = {
  plans: Plan[]; exercises: Exercise[]; people: Person[]; can_manage: boolean;
  stats: { plans_overdue: number; drills_this_year: number; open_actions: number; late_actions: number };
};

const TYPE: Record<string, string> = {
  fire_drill: 'Fire drill', evacuation: 'Evacuation', tabletop: 'Tabletop exercise', dr_test: 'Disaster recovery test', outage: 'Power or IT failure'
};
const RECOVERS = (t: string) => t === 'fire_drill' || t === 'evacuation' ? 'Time to evacuate' : 'Time to recover';
const PLAN_STATUS: Record<string, { label: string; tone: 'good' | 'info' | 'muted' }> = {
  active: { label: 'Active', tone: 'good' }, draft: { label: 'Draft', tone: 'info' }, retired: { label: 'Retired', tone: 'muted' }
};
const EX_STATUS: Record<string, { label: string; tone: 'good' | 'info' | 'muted' }> = {
  completed: { label: 'Completed', tone: 'good' }, planned: { label: 'Planned', tone: 'info' }, cancelled: { label: 'Cancelled', tone: 'muted' }
};
const hours = (v: number | null) => (v === null || v === undefined ? '-' : `${num(v, 2)} h`);
const minutes = (v: number | null) => (v === null || v === undefined ? '-' : `${num(v, 1)} min`);

type Tab = 'plans' | 'exercises';
type PlanView = 'all' | 'review' | 'draft';
type ExView = 'all' | 'open' | 'missed' | 'planned';
const TITLE = 'Business continuity';
const LINE = 'Plans to keep each critical process and site running, and a record of every drill and test, what went wrong and who fixes it.';

function ContinuityApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const { data, error, reload } = useRpc<Data>('continuity');
  const [tab, setTab] = useState<Tab>('plans');
  const [q, setQ] = useState('');
  const [planView, setPlanView] = useState<PlanView>('all');
  const [exView, setExView] = useState<ExView>('all');
  const [openPlan, setOpenPlan] = useState<string | null>(null);
  const [openEx, setOpenEx] = useState<string | null>(null);
  const [editPlan, setEditPlan] = useState<Plan | 'new' | null>(null);
  const [editEx, setEditEx] = useState<Exercise | { plan_id: string } | 'new' | null>(null);

  useEffect(() => {
    if (typeof router.query.plan === 'string') { setTab('plans'); setOpenPlan(router.query.plan); }
    if (typeof router.query.exercise === 'string') { setTab('exercises'); setOpenEx(router.query.exercise); }
  }, [router.query.plan, router.query.exercise]);

  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;
  const today = todayIso();
  const active = data.plans.filter((p) => p.status === 'active');
  const overdue = (p: Plan) => p.status === 'active' && !!p.review_on && p.review_on < today;
  const openCount = (e: Exercise) => e.actions.filter((a) => a.status === 'open').length;

  const plansMatching = data.plans.filter((p) => hasText(q, p.name, p.scope_name, p.owner, p.dependencies));
  const inPlanView = (p: Plan, v: PlanView) => v === 'all' || (v === 'review' ? overdue(p) : p.status === 'draft');
  const shownPlans = plansMatching.filter((p) => inPlanView(p, planView));
  const planCount = (v: PlanView) => plansMatching.filter((p) => inPlanView(p, v)).length;

  const exMatching = data.exercises.filter((e) => hasText(q, TYPE[e.exercise_type], e.title, e.site, e.plan, e.findings));
  const inExView = (e: Exercise, v: ExView) => v === 'all' || (v === 'open' ? openCount(e) > 0 : v === 'missed' ? e.target_met === false : e.status === 'planned');
  const shownEx = exMatching.filter((e) => inExView(e, exView));
  const exCount = (v: ExView) => exMatching.filter((e) => inExView(e, v)).length;

  const plan = data.plans.find((p) => p.id === openPlan) || null;
  const exercise = data.exercises.find((e) => e.id === openEx) || null;
  const closeQuery = () => { if (router.query.plan || router.query.exercise) router.replace('/dashboard/governance/continuity', undefined, { shallow: true }); };

  return (
    <GovPage title={TITLE} line={LINE} actions={canEdit ? (
      <>
        <button onClick={() => setEditEx('new')}>Record a drill</button>
        <button className="primary" onClick={() => setEditPlan('new')}>New plan</button>
      </>
    ) : undefined}>
      <div className="stats">
        <Stat label="Plans overdue for review" value={data.stats.plans_overdue} tone={data.stats.plans_overdue ? 'warn' : 'good'}
          note={`${active.length} active ${active.length === 1 ? 'plan' : 'plans'}, each reviewed once a year`} />
        <Stat label="Drills this year" value={data.stats.drills_this_year} tone={data.stats.drills_this_year ? 'good' : 'warn'}
          note={`${data.exercises.filter((e) => e.status === 'completed' && e.target_met === false && e.held_on.slice(0, 4) === today.slice(0, 4)).length} missed the target`} />
        <Stat label="Open actions" value={data.stats.open_actions} tone={data.stats.late_actions ? 'bad' : data.stats.open_actions ? 'warn' : 'good'}
          note={data.stats.late_actions ? `${data.stats.late_actions} past the due date` : 'Follow-ups from drills and tests'} />
      </div>

      <Tabs<Tab> value={tab} onChange={setTab} options={[{ id: 'plans', label: `Plans (${data.plans.length})` }, { id: 'exercises', label: `Exercises and drills (${data.exercises.length})` }]} />

      {tab === 'plans' && (
        <div className="card table-wrap">
          {data.plans.length === 0 ? (
            <EmptyState icon="docs" title="No continuity plans yet" line="Start with the process you can least afford to lose, such as taking orders or paying staff. Set how fast it must be back and how much data you can lose."
              action={canEdit ? { label: 'New plan', onClick: () => setEditPlan('new') } : undefined} />
          ) : (
            <>
              <ListFilter<PlanView> q={q} onQ={setQ} placeholder="Search plans" value={planView} onChange={setPlanView} shown={shownPlans.length} noun="plans"
                options={[{ value: 'all', label: `All (${planCount('all')})` }, { value: 'review', label: `Review overdue (${planCount('review')})` }, { value: 'draft', label: `Draft (${planCount('draft')})` }]} />
              {shownPlans.length === 0 ? <EmptyState compact icon="docs" title="No plans match" line="Try another search or filter." action={{ label: 'Clear filters', onClick: () => { setQ(''); setPlanView('all'); } }} /> : (
                <table>
                  <thead><tr><th>Plan</th><th>Owner</th><th className="num">Recover within</th><th className="num">Data loss up to</th><th>Last drill</th><th>Review</th><th>Status</th></tr></thead>
                  <tbody>
                    {shownPlans.map((p) => (
                      <tr key={p.id} {...openRow(() => setOpenPlan(p.id))}>
                        <td className="wrap"><strong>{p.name}</strong><div className="muted small">{p.scope_type === 'site' ? 'Site' : 'Process'}{p.scope_name ? `: ${p.scope_name}` : ''}</div></td>
                        <td>{p.owner || <span className="muted">No owner</span>}</td>
                        <td className="num">{hours(p.rto_hours)}</td>
                        <td className="num">{hours(p.rpo_hours)}</td>
                        <td>{p.last_exercise_on ? day(p.last_exercise_on) : <span className="muted">Never</span>}</td>
                        <td>{p.review_on ? <span className={overdue(p) ? g.bad : ''}>{day(p.review_on)}</span> : '-'}</td>
                        <td><Pill tone={PLAN_STATUS[p.status].tone}>{PLAN_STATUS[p.status].label}</Pill></td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              )}
            </>
          )}
        </div>
      )}

      {tab === 'exercises' && (
        <div className="card table-wrap">
          {data.exercises.length === 0 ? (
            <EmptyState icon="clock" title="No drills recorded yet" line="Record your last fire drill or evacuation: the date, how many took part and how long it took. Plan the next one here too."
              action={canEdit ? { label: 'Record a drill', onClick: () => setEditEx('new') } : undefined} />
          ) : (
            <>
              <ListFilter<ExView> q={q} onQ={setQ} placeholder="Search drills and tests" value={exView} onChange={setExView} shown={shownEx.length} noun="exercises"
                options={[{ value: 'all', label: `All (${exCount('all')})` }, { value: 'open', label: `Open actions (${exCount('open')})` }, { value: 'missed', label: `Missed target (${exCount('missed')})` }, { value: 'planned', label: `Planned (${exCount('planned')})` }]} />
              {shownEx.length === 0 ? <EmptyState compact icon="clock" title="Nothing matches" line="Try another search or filter." action={{ label: 'Clear filters', onClick: () => { setQ(''); setExView('all'); } }} /> : (
                <table>
                  <thead><tr><th>Date</th><th>Exercise</th><th>Site</th><th className="num">People</th><th className="num">Time taken</th><th>Target</th><th>Actions</th><th>Status</th></tr></thead>
                  <tbody>
                    {shownEx.map((e) => {
                      const open = openCount(e);
                      return (
                        <tr key={e.id} {...openRow(() => setOpenEx(e.id))}>
                          <td>{day(e.held_on)}</td>
                          <td className="wrap"><strong>{e.title || TYPE[e.exercise_type]}</strong><div className="muted small">{e.title ? TYPE[e.exercise_type] : ''}{e.plan ? `${e.title ? ' · ' : ''}${e.plan}` : ''}</div></td>
                          <td>{e.site || '-'}</td>
                          <td className="num">{e.participants ?? '-'}</td>
                          <td className="num">{minutes(e.duration_minutes)}{e.target_minutes !== null && <div className="muted small">target {minutes(e.target_minutes)}</div>}</td>
                          <td>{e.target_met === null ? <span className="muted small">-</span> : <Pill tone={e.target_met ? 'good' : 'bad'}>{e.target_met ? 'Met' : 'Missed'}</Pill>}</td>
                          <td>{e.actions.length === 0 ? <span className="muted small">None</span> : open ? <Pill tone="warn">{open} open</Pill> : <Pill tone="good">All done</Pill>}</td>
                          <td><Pill tone={EX_STATUS[e.status].tone}>{EX_STATUS[e.status].label}</Pill></td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              )}
            </>
          )}
        </div>
      )}

      <Drawer open={!!plan} title={plan?.name || ''} subtitle={plan ? `${plan.scope_type === 'site' ? 'Site' : 'Process'}${plan.scope_name ? `: ${plan.scope_name}` : ''}` : ''} width={640}
        onClose={() => { setOpenPlan(null); closeQuery(); }}
        footer={plan && canEdit ? <><button onClick={() => setEditEx({ plan_id: plan.id })}>Record a drill</button><button onClick={() => setEditPlan(plan)}>Edit</button></> : undefined}>
        {plan && <PlanDetail plan={plan} exercises={data.exercises.filter((e) => e.plan_id === plan.id)} canEdit={canEdit} onChanged={reload}
          onOpenExercise={(id) => { setOpenPlan(null); setTab('exercises'); setOpenEx(id); }} />}
      </Drawer>

      <Drawer open={!!exercise} title={exercise ? (exercise.title || TYPE[exercise.exercise_type]) : ''} subtitle={exercise ? `${TYPE[exercise.exercise_type]} · ${day(exercise.held_on)}` : ''} width={640}
        onClose={() => { setOpenEx(null); closeQuery(); }}
        footer={exercise && canEdit ? <button onClick={() => setEditEx(exercise)}>Edit</button> : undefined}>
        {exercise && <ExerciseDetail exercise={exercise} people={data.people} canEdit={canEdit} onChanged={reload} />}
      </Drawer>

      {editPlan && <PlanForm plan={editPlan === 'new' ? null : editPlan} people={data.people} canDelete={data.can_manage} onClose={() => setEditPlan(null)}
        onSaved={(id) => { setEditPlan(null); reload(); setTab('plans'); setOpenPlan(id); }} onDeleted={() => { setEditPlan(null); setOpenPlan(null); reload(); }} />}
      {editEx && <ExerciseForm exercise={editEx === 'new' || !('id' in editEx) ? null : editEx} planId={editEx !== 'new' && !('id' in editEx) ? editEx.plan_id : undefined}
        plans={data.plans} canDelete={data.can_manage} onClose={() => setEditEx(null)}
        onSaved={(id) => { setEditEx(null); reload(); setOpenPlan(null); setTab('exercises'); setOpenEx(id); }} onDeleted={() => { setEditEx(null); setOpenEx(null); reload(); }} />}
    </GovPage>
  );
}

function PlanDetail({ plan, exercises, canEdit, onChanged, onOpenExercise }: { plan: Plan; exercises: Exercise[]; canEdit: boolean; onChanged: () => void; onOpenExercise: (id: string) => void }) {
  const { busy, run } = useSubmit();
  const due = plan.status === 'active' && !!plan.review_on && plan.review_on < todayIso();
  const reviewed = () => run(async () => {
    try {
      const next = await rpc<string>('grc', 'review_continuity_plan', { p_id: plan.id });
      toast.success('Marked as reviewed', { detail: `Next review ${day(next)}.` });
      onChanged();
    } catch (err: any) { toast.error('Couldn’t mark it reviewed', { detail: err.message }); }
  });
  return (
    <div>
      {due && (
        <div className={g.section}>
          <p className="notice" style={{ margin: 0 }}>This plan was due for review on {day(plan.review_on)}. Read it through with the owner, update anything that changed, then mark it reviewed.</p>
        </div>
      )}
      <div className={g.section}>
        <dl className={g.kv}>
          <div><dt>Owner</dt><dd>{plan.owner || 'No owner'}</dd></div>
          <div><dt>Back up and running within</dt><dd>{hours(plan.rto_hours)}</dd></div>
          <div><dt>Most data we can lose</dt><dd>{hours(plan.rpo_hours)}</dd></div>
          <div><dt>Last reviewed</dt><dd>{plan.last_reviewed_on ? day(plan.last_reviewed_on) : 'Not yet'}</dd></div>
          <div><dt>Next review</dt><dd className={due ? g.bad : ''}>{plan.review_on ? `${day(plan.review_on)} (${dueText(plan.review_on).toLowerCase()})` : '-'}</dd></div>
          <div><dt>Status</dt><dd>{PLAN_STATUS[plan.status].label}</dd></div>
        </dl>
        {canEdit && plan.status !== 'retired' && <div className={g.actions}><button className="small" disabled={busy} onClick={reviewed}>Mark reviewed today</button></div>}
      </div>
      <div className={g.section}>
        <h4>Critical dependencies</h4>
        {plan.dependencies ? <pre className={g.doc}>{plan.dependencies}</pre> : <span className="muted small">None recorded. List the systems, suppliers, people and buildings this needs.</span>}
      </div>
      <div className={g.section}>
        <h4>Plan</h4>
        {plan.plan_text ? <pre className={g.doc}>{plan.plan_text}</pre> : <span className="muted small">No plan text yet. Write the steps to follow, who calls whom, and where to work from.</span>}
      </div>
      <div className={g.section}>
        <h4>Drills and tests<span className="muted small">{exercises.length}</span></h4>
        {exercises.length === 0 ? <span className="muted small">This plan hasn’t been tested yet.</span> : (
          <ul className={g.list}>
            {exercises.map((e) => (
              <li key={e.id}>
                <div className={g.grow}><button type="button" className="link" onClick={() => onOpenExercise(e.id)}>{e.title || TYPE[e.exercise_type]}</button><span className="muted small">{day(e.held_on)} · {minutes(e.duration_minutes)}</span></div>
                {e.target_met === null ? <Pill tone={EX_STATUS[e.status].tone}>{EX_STATUS[e.status].label}</Pill> : <Pill tone={e.target_met ? 'good' : 'bad'}>{e.target_met ? 'Met' : 'Missed'}</Pill>}
              </li>
            ))}
          </ul>
        )}
      </div>
    </div>
  );
}

function ExerciseDetail({ exercise, people, canEdit, onChanged }: { exercise: Exercise; people: Person[]; canEdit: boolean; onChanged: () => void }) {
  const [form, setForm] = useState({ action: '', owner_id: '', due_on: '' });
  const [editing, setEditing] = useState<Action | null>(null);
  const { busy, run } = useSubmit();
  const save = (a: Partial<Action> & { id?: string }, done: string) => run(async () => {
    try {
      await rpc('grc', 'save_continuity_action', { p_id: a.id || null, p_data: { exercise_id: exercise.id, ...a } });
      toast.success(done);
      setForm({ action: '', owner_id: '', due_on: '' });
      setEditing(null);
      onChanged();
    } catch (err: any) { toast.error('Couldn’t save the action', { detail: err.message }); }
  });
  const remove = (a: Action) => {
    if (!confirmDelete(`the action "${a.action}"`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_continuity', { p_kind: 'action', p_id: a.id }); toast.success('Action deleted'); onChanged(); } catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
    });
  };
  const add = (e: FormEvent) => { e.preventDefault(); save({ action: form.action, owner_id: form.owner_id || null, due_on: form.due_on || null, status: 'open' }, 'Action added'); };
  const open = exercise.actions.filter((a) => a.status === 'open').length;

  return (
    <div>
      <div className={g.section}>
        <dl className={g.kv}>
          <div><dt>Type</dt><dd>{TYPE[exercise.exercise_type]}</dd></div>
          <div><dt>Plan</dt><dd>{exercise.plan || 'Not linked to a plan'}</dd></div>
          <div><dt>Site</dt><dd>{exercise.site || '-'}</dd></div>
          <div><dt>People taking part</dt><dd>{exercise.participants ?? '-'}</dd></div>
          <div><dt>{RECOVERS(exercise.exercise_type)}</dt><dd>{minutes(exercise.duration_minutes)}</dd></div>
          <div><dt>Target</dt><dd>{minutes(exercise.target_minutes)}</dd></div>
          <div><dt>Target met</dt><dd>{exercise.target_met === null ? '-' : exercise.target_met ? 'Yes' : <span className={g.bad}>No</span>}</dd></div>
          <div><dt>Status</dt><dd>{EX_STATUS[exercise.status].label}</dd></div>
        </dl>
      </div>
      <div className={g.section}>
        <h4>Findings</h4>
        {exercise.findings ? <pre className={g.doc}>{exercise.findings}</pre> : <span className="muted small">No findings recorded.</span>}
      </div>
      <div className={g.section}>
        <h4>Follow-up actions<span className="muted small">{open} open of {exercise.actions.length}</span></h4>
        {exercise.actions.length > 0 && (
          <ul className={g.list}>
            {exercise.actions.map((a) => editing?.id === a.id ? (
              <li key={a.id}>
                <form className={`${g.fields} ${g.grow}`} onSubmit={(e) => { e.preventDefault(); save({ id: a.id, action: editing.action, owner_id: editing.owner_id || null, due_on: editing.due_on || null, status: editing.status }, 'Saved'); }}>
                  <label>Action<input required maxLength={500} value={editing.action} onChange={(e) => setEditing({ ...editing, action: e.target.value })} /></label>
                  <div className="form-grid">
                    <PersonSelect people={people} value={editing.owner_id || ''} onChange={(v) => setEditing({ ...editing, owner_id: v })} />
                    <label>Due<input type="date" value={editing.due_on || ''} onChange={(e) => setEditing({ ...editing, due_on: e.target.value })} /></label>
                  </div>
                  <div className="form-actions"><button type="button" className="danger" disabled={busy} onClick={() => remove(a)} style={{ marginRight: 'auto' }}>Delete</button><button type="button" onClick={() => setEditing(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
                </form>
              </li>
            ) : (
              <li key={a.id}>
                <div className={g.grow}>
                  <strong style={a.status === 'done' ? { textDecoration: 'line-through', fontWeight: 400 } : undefined}>{a.action}</strong>
                  <span className="muted small">{a.owner || 'No owner'}{a.status === 'done' ? ` · done ${day(a.done_on)}` : a.due_on ? ` · ${dueText(a.due_on).toLowerCase()}` : ''}</span>
                </div>
                {canEdit ? (
                  <span className={g.actions}>
                    <button className="small" disabled={busy} onClick={() => setEditing(a)}>Edit</button>
                    <button className="small" disabled={busy} onClick={() => save({ id: a.id, action: a.action, owner_id: a.owner_id, due_on: a.due_on, status: a.status === 'done' ? 'open' : 'done' }, a.status === 'done' ? 'Reopened' : 'Marked done')}>{a.status === 'done' ? 'Reopen' : 'Done'}</button>
                  </span>
                ) : <Pill tone={a.status === 'done' ? 'good' : a.due_on && a.due_on < todayIso() ? 'bad' : 'warn'}>{a.status === 'done' ? 'Done' : 'Open'}</Pill>}
              </li>
            ))}
          </ul>
        )}
        {canEdit && (
          <form onSubmit={add} className={g.fields}>
            <label>New action<input required maxLength={500} value={form.action} onChange={(e) => setForm({ ...form, action: e.target.value })} placeholder="For example: keep fire door B clear of pallets" /></label>
            <div className="form-grid">
              <PersonSelect people={people} value={form.owner_id} onChange={(v) => setForm({ ...form, owner_id: v })} />
              <label>Due<input type="date" value={form.due_on} onChange={(e) => setForm({ ...form, due_on: e.target.value })} /></label>
            </div>
            <div className="form-actions"><button className="primary small" disabled={busy || !form.action.trim()}>Add action</button></div>
          </form>
        )}
      </div>
    </div>
  );
}

function PlanForm({ plan, people, canDelete, onClose, onSaved, onDeleted }: { plan: Plan | null; people: Person[]; canDelete: boolean; onClose: () => void; onSaved: (id: string) => void; onDeleted: () => void }) {
  const [form, setForm] = useState({
    name: plan?.name || '', scope_type: plan?.scope_type || 'process', scope_name: plan?.scope_name || '',
    owner_id: plan?.owner_id || people.find((p) => p.is_me)?.id || '',
    rto_hours: plan?.rto_hours?.toString() ?? '', rpo_hours: plan?.rpo_hours?.toString() ?? '',
    dependencies: plan?.dependencies || '', plan_text: plan?.plan_text || '', status: plan?.status || 'active', review_on: plan?.review_on || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('grc', 'save_continuity_plan', { p_id: plan?.id || null, p_data: form });
        toast.success(plan ? 'Saved' : 'Plan added', { detail: plan ? undefined : form.review_on ? undefined : 'Next review is set a year from today.' });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!plan || !confirmDelete(`${plan.name}. Its drills stay on record without the link`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_continuity', { p_kind: 'plan', p_id: plan.id }); toast.success('Plan deleted'); onDeleted(); } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={plan ? 'Edit plan' : 'New continuity plan'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Name<input required maxLength={200} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="For example: Taking and shipping orders" /></label>
        <div className="form-grid">
          <label>Covers<select value={form.scope_type} onChange={(e) => set('scope_type', e.target.value)}><option value="process">A process</option><option value="site">A site</option></select></label>
          <label>{form.scope_type === 'site' ? 'Site' : 'Process'}<input maxLength={200} value={form.scope_name} onChange={(e) => set('scope_name', e.target.value)} placeholder={form.scope_type === 'site' ? 'Main warehouse, Dubai' : 'Order to dispatch'} /></label>
          <PersonSelect people={people} value={form.owner_id} onChange={(v) => set('owner_id', v)} />
          <label>Status<select value={form.status} onChange={(e) => set('status', e.target.value)}><option value="active">Active</option><option value="draft">Draft</option><option value="retired">Retired</option></select></label>
          <label>Recover within (hours)<input type="number" min="0" max="8760" step="0.25" inputMode="decimal" value={form.rto_hours} onChange={(e) => set('rto_hours', e.target.value)} placeholder="4" /></label>
          <label>Most data we can lose (hours)<input type="number" min="0" max="8760" step="0.25" inputMode="decimal" value={form.rpo_hours} onChange={(e) => set('rpo_hours', e.target.value)} placeholder="1" /></label>
          <label>Next review<input type="date" value={form.review_on} onChange={(e) => set('review_on', e.target.value)} /></label>
        </div>
        <span className="muted small" style={{ marginTop: -4 }}>Recovery time is how long until the process works again. Recovery point is how much recent work you could lose, such as the time since the last backup.</span>
        <label>Critical dependencies<textarea maxLength={4000} value={form.dependencies} onChange={(e) => set('dependencies', e.target.value)} placeholder="Systems, suppliers, key people, buildings, power and internet" /></label>
        <label>Plan<textarea style={{ minHeight: 200 }} maxLength={100000} value={form.plan_text} onChange={(e) => set('plan_text', e.target.value)} placeholder="Who declares an incident, who calls whom, where to work from, how to restore systems, how to tell customers" /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {plan && canDelete && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

function ExerciseForm({ exercise, planId, plans, canDelete, onClose, onSaved, onDeleted }: {
  exercise: Exercise | null; planId?: string; plans: Plan[]; canDelete: boolean; onClose: () => void; onSaved: (id: string) => void; onDeleted: () => void;
}) {
  const [form, setForm] = useState({
    exercise_type: exercise?.exercise_type || 'fire_drill', title: exercise?.title || '', plan_id: exercise?.plan_id || planId || '',
    held_on: exercise?.held_on || todayIso(), site: exercise?.site || '', participants: exercise?.participants?.toString() ?? '',
    duration_minutes: exercise?.duration_minutes?.toString() ?? '', target_minutes: exercise?.target_minutes?.toString() ?? '',
    target_met: exercise?.target_met === null || exercise?.target_met === undefined ? '' : String(exercise.target_met),
    findings: exercise?.findings || '', status: exercise?.status || 'completed'
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const auto = form.duration_minutes !== '' && form.target_minutes !== '' ? Number(form.duration_minutes) <= Number(form.target_minutes) : null;
  const pickPlan = (id: string) => {
    const p = plans.find((x) => x.id === id);
    setForm((now) => ({
      ...now, plan_id: id,
      site: now.site || (p?.scope_type === 'site' ? p.scope_name : ''),
      target_minutes: now.target_minutes || (p?.rto_hours !== null && p?.rto_hours !== undefined && ['dr_test', 'outage'].includes(now.exercise_type) ? String(Number(p.rto_hours) * 60) : '')
    }));
  };
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('grc', 'save_continuity_exercise', { p_id: exercise?.id || null, p_data: form });
        toast.success(exercise ? 'Saved' : form.status === 'planned' ? 'Drill planned' : 'Drill recorded', { detail: exercise ? undefined : 'Add follow-up actions from the drill.' });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!exercise || !confirmDelete('this exercise and its follow-up actions')) return;
    run(async () => {
      try { await rpc('grc', 'delete_continuity', { p_kind: 'exercise', p_id: exercise.id }); toast.success('Exercise deleted'); onDeleted(); } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={exercise ? 'Edit exercise' : 'Record a drill or test'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Type<select value={form.exercise_type} onChange={(e) => set('exercise_type', e.target.value)}>{Object.entries(TYPE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Status<select value={form.status} onChange={(e) => set('status', e.target.value)}><option value="completed">Completed</option><option value="planned">Planned</option><option value="cancelled">Cancelled</option></select></label>
          <label>Date<input type="date" required value={form.held_on} onChange={(e) => set('held_on', e.target.value)} /></label>
          <label>Plan tested<select value={form.plan_id} onChange={(e) => pickPlan(e.target.value)}><option value="">No plan</option>
            {plans.filter((p) => p.status !== 'retired' || p.id === form.plan_id).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
          <label>Name (optional)<input maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="Q4 evacuation, night shift" /></label>
          <label>Site<input maxLength={200} value={form.site} onChange={(e) => set('site', e.target.value)} placeholder="Head office" /></label>
        </div>
        {form.status === 'completed' && (
          <div className="form-grid">
            <label>People taking part<input type="number" min="0" step="1" inputMode="numeric" value={form.participants} onChange={(e) => set('participants', e.target.value)} /></label>
            <label>{RECOVERS(form.exercise_type)} (minutes)<input type="number" min="0" step="0.1" inputMode="decimal" value={form.duration_minutes} onChange={(e) => set('duration_minutes', e.target.value)} /></label>
            <label>Target (minutes)<input type="number" min="0" step="0.1" inputMode="decimal" value={form.target_minutes} onChange={(e) => set('target_minutes', e.target.value)} /></label>
            <label>Target met<select value={form.target_met} onChange={(e) => set('target_met', e.target.value)}>
              <option value="">{auto === null ? 'Not set' : `Work it out (${auto ? 'yes' : 'no'})`}</option><option value="true">Yes</option><option value="false">No</option></select></label>
          </div>
        )}
        <label>Findings<textarea maxLength={8000} value={form.findings} onChange={(e) => set('findings', e.target.value)} placeholder="What went well, what slowed people down, anything that didn’t work" /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {exercise && canDelete && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}
