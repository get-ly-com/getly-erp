import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Meter, Person, PersonSelect, Pill, Stat, Tabs, confirmDelete, day, dueText, hasText, ListFilter, money, openRow, todayIso } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable, SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';
import s from '@/styles/customer-onboarding.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Customer onboarding. Each plan is a project of kind "onboarding", built from a template, so the
// full task view is also in Projects. Data comes from projects.onboarding_* (migration 853).

export default function Onboarding() {
  return <AppShell><OnboardingApp /></AppShell>;
}

const PHASES = [
  { id: 'kickoff', label: 'Kickoff' },
  { id: 'setup', label: 'Setup' },
  { id: 'data_import', label: 'Data import' },
  { id: 'training', label: 'Training' },
  { id: 'go_live', label: 'Go-live' },
  { id: 'review', label: 'Review' }
] as const;
const phaseLabel = (id?: string | null) => PHASES.find((p) => p.id === id)?.label || 'Other';

const ROLES: Record<string, string> = {
  onboarding_manager: 'Onboarding manager',
  account_owner: 'Account owner',
  implementation: 'Implementation',
  trainer: 'Trainer',
  support: 'Support',
  customer: 'Customer'
};
const TEAM_ROLES = Object.keys(ROLES).filter((r) => r !== 'customer');

const HEALTH: Record<string, { label: string; tone: 'good' | 'warn' | 'bad' | 'info' | 'muted' }> = {
  on_track: { label: 'On track', tone: 'good' },
  at_risk: { label: 'At risk', tone: 'warn' },
  late: { label: 'Late', tone: 'bad' },
  live: { label: 'Live', tone: 'info' },
  cancelled: { label: 'Cancelled', tone: 'muted' }
};
const STATUS: Record<string, string> = { active: 'In onboarding', live: 'Live', handed_over: 'Handed over', cancelled: 'Cancelled' };
const WAITING: Record<string, string> = { us: 'Us', customer: 'The customer', third_party: 'A third party' };

type Stats = {
  tasks_total: number; tasks_done: number; tasks_overdue: number; customer_overdue: number; visible_tasks: number; blockers: number;
  progress: number; elapsed: number | null; phase: string; health: string; reasons: string[]; days_left: number | null; days_to_live: number | null;
};
type Plan = {
  id: string; project_id: string; name: string; number: string; status: string; company_id: string | null; company_name: string | null;
  deal_id: string | null; deal_title: string | null; deal_value: number | null; template_name: string | null; owner_id: string | null; owner_name: string | null;
  account_manager_id: string | null; account_manager_name: string | null; start_date: string; target_go_live: string; went_live_on: string | null;
  nps: number | null; nps_comment: string | null; handover_note: string | null; handed_over_at: string | null; started_by: string; shared: boolean;
  can_manage: boolean; roles: Record<string, string>; stats: Stats;
};
type TemplateTask = { id?: string; phase: string; title: string; description?: string | null; owner_role: string; due_day: number; customer_visible: boolean };
type Template = { id: string; name: string; description: string | null; target_days: number; auto_start: boolean; archived: boolean; in_use: number; tasks: TemplateTask[] };
type WonDeal = { id: string; title: string; value: number | null; closed_at: string | null; company_id: string | null; company_name: string | null; owner_id: string | null; owner_name: string | null };
type Overview = {
  plans: Plan[]; templates: Template[]; won_deals: WonDeal[]; companies: { id: string; name: string }[]; people: Person[]; is_manager: boolean;
  stats: { active: number; on_track: number; at_risk: number; late: number; overdue_tasks: number; avg_days_to_live: number | null; nps: number | null; nps_answers: number };
};
type Task = {
  id: string; title: string; description: string | null; phase: string | null; owner_role: string | null; assignees: string[]; assignee_names: string[];
  due_date: string | null; done: boolean; customer_visible: boolean; overdue: boolean;
};
type Blocker = { id: string; title: string; detail: string | null; waiting_on: string; task_title: string | null; raised_by: string | null; raised_at: string; resolved_at: string | null; resolution: string | null };
type Detail = Plan & { share_token: string | null; tasks: Task[]; phases: { id: string; phase: string; label: string; due_date: string | null; reached_at: string | null }[]; blockers: Blocker[]; roles_named: Record<string, string> };

const TITLE = 'Customer onboarding';
const LINE = 'Every new customer gets a plan from kickoff to go-live, with owners and dates. The customer sees their part in the portal.';

function Page({ actions, children }: { actions?: ReactNode; children: ReactNode }) {
  return (
    <div className="stack">
      <CrmNav />
      <div className="page-head">
        <div><h1>{TITLE}</h1><p className="muted">{LINE}</p></div>
        {actions && <div className={g.actions}>{actions}</div>}
      </div>
      {children}
    </div>
  );
}

type View = 'active' | 'board' | 'done' | 'templates';

function OnboardingApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [view, setView] = useState<View>('active');
  const [q, setQ] = useState('');
  const [health, setHealth] = useState<'all' | 'on_track' | 'at_risk' | 'late'>('all');
  const [openId, setOpenId] = useState<string | null>(null);
  const [starting, setStarting] = useState<{ deal?: WonDeal } | null>(null);

  const load = useCallback(async () => {
    try { setData(await rpc<Overview>('projects', 'onboarding_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  // ?id= opens a plan, ?deal= starts one for a won deal (for a link from the deal page)
  useEffect(() => {
    if (typeof router.query.id === 'string') setOpenId(router.query.id);
  }, [router.query.id]);
  useEffect(() => {
    if (!data || typeof router.query.deal !== 'string') return;
    const existing = data.plans.find((p) => p.deal_id === router.query.deal);
    if (existing) setOpenId(existing.id);
    else {
      const deal = data.won_deals.find((d) => d.id === router.query.deal);
      if (deal) setStarting({ deal });
    }
  }, [data, router.query.deal]);

  if (!data) {
    return (
      <Page>
        {error ? <ErrorNotice title="Onboarding didn’t load" message={error} onRetry={load} />
          : <div className="stack" role="status" aria-label="Loading onboarding"><SkeletonStats count={4} /><SkeletonTable rows={6} columns={6} /></div>}
      </Page>
    );
  }

  const active = data.plans.filter((p) => p.status === 'active');
  const finished = data.plans.filter((p) => p.status !== 'active');
  const matching = active.filter((p) => hasText(q, p.name, p.company_name, p.owner_name, p.deal_title));
  const shown = matching.filter((p) => health === 'all' || p.stats.health === health);
  const templatesReady = data.templates.filter((t) => !t.archived && t.tasks.length > 0);
  const startButton = canEdit ? <button className="primary" onClick={() => setStarting({})} disabled={templatesReady.length === 0} title={templatesReady.length === 0 ? 'Add a template first' : undefined}>Start onboarding</button> : undefined;
  const closeDrawer = () => { setOpenId(null); if (router.query.id || router.query.deal) router.replace('/dashboard/crm/onboarding', undefined, { shallow: true }); };

  return (
    <Page actions={startButton}>
      <div className="stats">
        <Stat label="In onboarding" value={data.stats.active} note={`${data.stats.on_track} on track`} />
        <Stat label="At risk or late" value={data.stats.at_risk + data.stats.late} tone={data.stats.late ? 'bad' : data.stats.at_risk ? 'warn' : 'good'}
          note={`${data.stats.late} late, ${data.stats.overdue_tasks} overdue ${data.stats.overdue_tasks === 1 ? 'task' : 'tasks'}`} />
        <Stat label="Time to go-live" value={data.stats.avg_days_to_live !== null ? `${data.stats.avg_days_to_live} days` : '-'} note="Average over the last year" />
        <Stat label="Onboarding NPS" value={data.stats.nps !== null ? data.stats.nps : '-'} tone={data.stats.nps === null ? undefined : data.stats.nps >= 30 ? 'good' : data.stats.nps >= 0 ? 'warn' : 'bad'}
          note={data.stats.nps_answers ? `From ${data.stats.nps_answers} ${data.stats.nps_answers === 1 ? 'answer' : 'answers'} at handover` : 'Recorded at handover'} />
      </div>

      {data.won_deals.length > 0 && canEdit && (
        <section className="card">
          <h3 className={g.cardTitle}>Won deals waiting for onboarding<span className="muted small">{data.won_deals.length}</span></h3>
          <ul className={g.list}>
            {data.won_deals.slice(0, 6).map((d) => (
              <li key={d.id}>
                <div className={g.grow}>
                  <Link href={`/dashboard/crm/deal/${d.id}`}>{d.title}</Link>
                  <span className="muted small">{[d.company_name, d.value ? money(d.value) : null, d.closed_at ? `won ${day(d.closed_at)}` : null, d.owner_name].filter(Boolean).join(' · ')}</span>
                </div>
                <button className="small" disabled={templatesReady.length === 0} onClick={() => setStarting({ deal: d })}>Start plan</button>
              </li>
            ))}
          </ul>
          {data.won_deals.length > 6 && <span className="muted small">And {data.won_deals.length - 6} more. Start them from the button above.</span>}
        </section>
      )}

      <Tabs<View> value={view} onChange={setView} options={[
        { id: 'active', label: `Active (${active.length})` },
        { id: 'board', label: 'Board by phase' },
        { id: 'done', label: `Live and handed over (${finished.filter((p) => p.status !== 'cancelled').length})` },
        { id: 'templates', label: `Templates (${data.templates.length})` }
      ]} />

      {view === 'active' && (
        <div className="card table-wrap">
          {active.length === 0 ? (
            <EmptyState icon="projects" title="No customers in onboarding" line={templatesReady.length ? 'Start a plan when a deal is won, or mark a template to start plans on its own.' : 'Add a template first. The standard one has six phases and sixteen tasks you can change.'}
              action={canEdit ? (templatesReady.length ? { label: 'Start onboarding', onClick: () => setStarting({}) } : { label: 'Go to templates', onClick: () => setView('templates') }) : undefined} />
          ) : (
            <>
              <ListFilter<"all" | "on_track" | "at_risk" | "late"> q={q} onQ={setQ} placeholder="Search customers" value={health} onChange={setHealth} shown={shown.length} noun="plans"
                options={[
                  { value: 'all', label: `All (${matching.length})` },
                  { value: 'on_track', label: `On track (${matching.filter((p) => p.stats.health === 'on_track').length})` },
                  { value: 'at_risk', label: `At risk (${matching.filter((p) => p.stats.health === 'at_risk').length})` },
                  { value: 'late', label: `Late (${matching.filter((p) => p.stats.health === 'late').length})` }
                ]} />
              {shown.length === 0 ? <EmptyState compact icon="search" title="No plans match" action={{ label: 'Clear filters', onClick: () => { setQ(''); setHealth('all'); } }} /> : (
                <table>
                  <thead><tr><th>Customer</th><th>Owner</th><th>Phase</th><th>Progress</th><th>Go-live</th><th>Health</th></tr></thead>
                  <tbody>
                    {shown.map((p) => (
                      <tr key={p.id} {...openRow(() => setOpenId(p.id))}>
                        <td className="wrap"><strong>{p.company_name || p.name}</strong><div className="muted small">{p.deal_title || p.name}{p.started_by === 'deal_won' ? ' · started when won' : ''}</div></td>
                        <td>{p.owner_name || <span className="muted">No owner</span>}</td>
                        <td>{phaseLabel(p.stats.phase)}</td>
                        <td style={{ minWidth: 140 }}><Meter pct={p.stats.progress} tone={p.stats.health === 'on_track' ? 'good' : p.stats.health === 'late' ? 'bad' : 'warn'} label="Progress" /><span className="muted small">{p.stats.tasks_done} of {p.stats.tasks_total} tasks{p.stats.tasks_overdue ? ` · ${p.stats.tasks_overdue} overdue` : ''}</span></td>
                        <td>{day(p.target_go_live)}<div className={`small ${p.stats.days_left !== null && p.stats.days_left < 0 ? g.bad : 'muted'}`}>{dueText(p.target_go_live)}</div></td>
                        <td><Pill tone={HEALTH[p.stats.health]?.tone || 'muted'}>{HEALTH[p.stats.health]?.label || p.stats.health}</Pill>{p.stats.reasons[0] && <div className="muted small">{p.stats.reasons[0]}</div>}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              )}
            </>
          )}
        </div>
      )}

      {view === 'board' && (
        active.length === 0 ? <div className="card"><EmptyState compact icon="projects" title="No customers in onboarding" /></div> : (
          <div className={s.board} aria-label="Onboarding plans by current phase">
            {PHASES.map((ph) => {
              const inPhase = active.filter((p) => p.stats.phase === ph.id);
              return (
                <section key={ph.id} className={s.column} aria-label={ph.label}>
                  <h3>{ph.label}<span className="muted">{inPhase.length}</span></h3>
                  {inPhase.map((p) => (
                    <button key={p.id} type="button" className={s.planCard} onClick={() => setOpenId(p.id)}>
                      <strong>{p.company_name || p.name}</strong>
                      <Meter pct={p.stats.progress} tone={p.stats.health === 'on_track' ? 'good' : p.stats.health === 'late' ? 'bad' : 'warn'} label="Progress" />
                      <span className={s.meta}><Pill tone={HEALTH[p.stats.health]?.tone || 'muted'}>{HEALTH[p.stats.health]?.label}</Pill>{p.stats.progress}% · go-live {day(p.target_go_live)}</span>
                      {(p.stats.tasks_overdue > 0 || p.stats.blockers > 0) && <span className={`${s.meta} ${g.bad}`}>{[p.stats.tasks_overdue ? `${p.stats.tasks_overdue} overdue` : '', p.stats.blockers ? `${p.stats.blockers} blocked` : ''].filter(Boolean).join(' · ')}</span>}
                      {p.owner_name && <span className={s.meta}>{p.owner_name}</span>}
                    </button>
                  ))}
                  {inPhase.length === 0 && <span className="muted small">No one here</span>}
                </section>
              );
            })}
          </div>
        )
      )}

      {view === 'done' && (
        <div className="card table-wrap">
          {finished.length === 0 ? <EmptyState compact icon="paid" title="No customers live yet" line="Mark go-live from a plan, then hand over to account management." /> : (
            <table>
              <thead><tr><th>Customer</th><th>Status</th><th>Went live</th><th className="num">Days to go-live</th><th>Account manager</th><th className="num">NPS</th></tr></thead>
              <tbody>
                {finished.map((p) => (
                  <tr key={p.id} {...openRow(() => setOpenId(p.id))}>
                    <td className="wrap"><strong>{p.company_name || p.name}</strong><div className="muted small">{p.template_name || ''}</div></td>
                    <td><Pill tone={p.status === 'cancelled' ? 'muted' : p.status === 'live' ? 'warn' : 'good'}>{p.status === 'live' ? 'Live, not handed over' : STATUS[p.status]}</Pill></td>
                    <td>{day(p.went_live_on)}</td>
                    <td className="num">{p.stats.days_to_live ?? '-'}{p.stats.days_to_live !== null && <div className="muted small">planned {Math.round((new Date(p.target_go_live).getTime() - new Date(p.start_date).getTime()) / 86400000)}</div>}</td>
                    <td>{p.account_manager_name || '-'}</td>
                    <td className="num">{p.nps ?? '-'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}

      {view === 'templates' && <Templates data={data} onChanged={load} />}

      <Drawer open={!!openId} title={data.plans.find((p) => p.id === openId)?.company_name || data.plans.find((p) => p.id === openId)?.name || 'Onboarding plan'}
        subtitle={(() => { const p = data.plans.find((x) => x.id === openId); return p ? `${p.number} · ${STATUS[p.status]} · go-live ${day(p.target_go_live)}` : ''; })()}
        width={720} onClose={closeDrawer}>
        {openId && <PlanDetail id={openId} people={data.people} canEdit={canEdit} onChanged={load} onDeleted={() => { closeDrawer(); load(); }} />}
      </Drawer>

      {starting && <StartForm data={data} deal={starting.deal} onClose={() => setStarting(null)}
        onStarted={(id) => { setStarting(null); load(); setOpenId(id); setView('active'); }} />}
    </Page>
  );
}

// ------------------------------------------------------------------ start a plan
function StartForm({ data, deal, onClose, onStarted }: { data: Overview; deal?: WonDeal; onClose: () => void; onStarted: (id: string) => void }) {
  const ready = data.templates.filter((t) => !t.archived && t.tasks.length > 0);
  const me = data.people.find((p) => p.is_me)?.id || '';
  const first = ready.find((t) => t.auto_start) || ready[0];
  const addDays = (n: number) => { const d = new Date(`${todayIso()}T00:00:00`); d.setDate(d.getDate() + n); return d.toISOString().slice(0, 10); };
  const [form, setForm] = useState({
    template_id: first?.id || '', deal_id: deal?.id || '', company_id: deal?.company_id || '', name: '',
    start_date: todayIso(), target_go_live: addDays(first?.target_days || 30), owner_id: me
  });
  const [roles, setRoles] = useState<Record<string, string>>({ account_owner: deal?.owner_id || '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const chosen = ready.find((t) => t.id === form.template_id);
  const usedRoles = TEAM_ROLES.filter((r) => r !== 'onboarding_manager' && chosen?.tasks.some((t) => t.owner_role === r));

  const pickTemplate = (id: string) => {
    const t = ready.find((x) => x.id === id);
    setForm((now) => ({ ...now, template_id: id, target_go_live: t ? (() => { const d = new Date(`${now.start_date}T00:00:00`); d.setDate(d.getDate() + t.target_days); return d.toISOString().slice(0, 10); })() : now.target_go_live }));
  };
  const pickDeal = (id: string) => {
    const d = data.won_deals.find((x) => x.id === id);
    setForm((now) => ({ ...now, deal_id: id, company_id: d?.company_id || now.company_id }));
    if (d?.owner_id) setRoles((r) => ({ ...r, account_owner: d.owner_id || '' }));
  };

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const plan = await rpc<Plan>('projects', 'onboarding_start', { p_data: { ...form, deal_id: form.deal_id || null, company_id: form.company_id || null, owner_id: form.owner_id || null, roles } });
        toast.success('Onboarding started', { detail: `${plan.stats.tasks_total} tasks, go-live ${day(plan.target_go_live)}` });
        onStarted(plan.id);
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title="Start onboarding" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Template
          <select required value={form.template_id} onChange={(e) => pickTemplate(e.target.value)}>
            {ready.map((t) => <option key={t.id} value={t.id}>{t.name} ({t.tasks.length} tasks, {t.target_days} days)</option>)}
          </select>
        </label>
        <label>Won deal
          <select value={form.deal_id} onChange={(e) => pickDeal(e.target.value)}>
            <option value="">No deal, choose the company below</option>
            {deal && !data.won_deals.some((d) => d.id === deal.id) && <option value={deal.id}>{deal.title}</option>}
            {data.won_deals.map((d) => <option key={d.id} value={d.id}>{d.title}{d.company_name ? ` · ${d.company_name}` : ''}</option>)}
          </select>
        </label>
        <label>Customer company
          <select value={form.company_id} onChange={(e) => set('company_id', e.target.value)} required={!form.deal_id}>
            <option value="">{form.deal_id ? 'From the deal' : 'Choose a company'}</option>
            {data.companies.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
          </select>
        </label>
        <div className="form-grid">
          <label>Kickoff<input type="date" required value={form.start_date} onChange={(e) => set('start_date', e.target.value)} /></label>
          <label>Target go-live<input type="date" required min={form.start_date} value={form.target_go_live} onChange={(e) => set('target_go_live', e.target.value)} /></label>
          <PersonSelect people={data.people} value={form.owner_id} onChange={(v) => set('owner_id', v)} label="Onboarding manager" />
          {usedRoles.map((r) => <PersonSelect key={r} people={data.people} value={roles[r] || ''} onChange={(v) => setRoles((now) => ({ ...now, [r]: v }))} label={ROLES[r]} />)}
        </div>
        <label>Plan name (optional)<input maxLength={200} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="Company name and onboarding" /></label>
        {chosen && <p className="muted small" style={{ margin: 0 }}>Task dates are spread between kickoff and go-live as in the template. Review tasks keep their gap after go-live. Tasks owned by the customer are left unassigned.</p>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || !chosen}>Start</button></div>
      </form>
    </Modal>
  );
}

// ------------------------------------------------------------------ one plan
function PlanDetail({ id, people, canEdit, onChanged, onDeleted }: { id: string; people: Person[]; canEdit: boolean; onChanged: () => void; onDeleted: () => void }) {
  const [d, setD] = useState<Detail | null>(null);
  const [error, setError] = useState('');
  const [modal, setModal] = useState<'settings' | 'golive' | 'handover' | 'blocker' | 'task' | null>(null);
  const { busy, run } = useSubmit();
  const load = useCallback(async () => {
    try { setD(await rpc<Detail>('projects', 'onboarding_detail', { p_id: id })); setError(''); } catch (err: any) { setError(err.message); }
  }, [id]);
  useEffect(() => { setD(null); load(); }, [load]);
  const refresh = () => { load(); onChanged(); };

  const changeTask = (task: Task, change: Record<string, unknown>, ok?: string) => run(async () => {
    try { await rpc('projects', 'onboarding_task', { p_id: task.id, p_data: change }); if (ok) toast.success(ok); refresh(); } catch (err: any) { toast.error('Couldn’t save the task', { detail: err.message }); }
  });
  const resolve = (b: Blocker, resolved: boolean) => run(async () => {
    const resolution = resolved ? window.prompt('How was it resolved? (optional)') : null;
    if (resolved && resolution === null) return;
    try { await rpc('projects', 'onboarding_blocker', { p_id: b.id, p_data: { resolved, resolution } }); refresh(); } catch (err: any) { toast.error('Couldn’t save', { detail: err.message }); }
  });
  const share = (on: boolean) => run(async () => {
    try { await rpc('projects', 'onboarding_share', { p_id: id, p_on: on }); toast.success(on ? 'Share link made' : 'Share link turned off'); refresh(); } catch (err: any) { toast.error('Couldn’t change the link', { detail: err.message }); }
  });
  const reopen = () => run(async () => {
    try { await rpc('projects', 'onboarding_save', { p_id: id, p_data: { status: 'active' } }); toast.success('Plan reopened'); refresh(); } catch (err: any) { toast.error('Couldn’t reopen', { detail: err.message }); }
  });

  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!d) return <div role="status" aria-label="Loading"><SkeletonText lines={8} /></div>;
  const st = d.stats;
  const editable = canEdit && d.status !== 'cancelled';
  const manage = canEdit && d.can_manage;
  const overdue = d.tasks.filter((t) => t.overdue);
  const openBlockers = d.blockers.filter((b) => !b.resolved_at);
  const link = d.share_token && typeof window !== 'undefined' ? `${window.location.origin}/onboarding-plan/${d.share_token}` : '';

  return (
    <div>
      <div className={g.section}>
        <div className={g.actions} style={{ justifyContent: 'space-between', alignItems: 'center' }}>
          <Pill tone={HEALTH[st.health]?.tone || 'muted'}>{HEALTH[st.health]?.label || st.health}</Pill>
          <div className={g.actions}>
            {manage && d.status === 'active' && <button className="small primary" onClick={() => setModal('golive')}>Mark go-live</button>}
            {manage && d.status === 'live' && <button className="small primary" onClick={() => setModal('handover')}>Hand over</button>}
            {manage && d.status === 'cancelled' && <button className="small" disabled={busy} onClick={reopen}>Reopen</button>}
            {manage && <button className="small" onClick={() => setModal('settings')}>Edit plan</button>}
            <Link className="button small" href={`/dashboard/projects/${d.project_id}`}>Open in Projects</Link>
          </div>
        </div>
        <Meter pct={st.progress} tone={st.health === 'on_track' || st.health === 'live' ? 'good' : st.health === 'late' ? 'bad' : 'warn'} label="Progress" />
        <span className="muted small">{st.progress}% done, {st.tasks_done} of {st.tasks_total} tasks. Kickoff {day(d.start_date)}, go-live {d.went_live_on ? `reached ${day(d.went_live_on)} (${st.days_to_live} days)` : `${day(d.target_go_live)}, ${dueText(d.target_go_live).toLowerCase()}`}.</span>
        {st.reasons.length > 0 && <ul className="muted small" style={{ margin: 0, paddingLeft: 18 }}>{st.reasons.map((r) => <li key={r}>{r}</li>)}</ul>}
        <dl className={g.kv}>
          <div><dt>Customer</dt><dd>{d.company_id ? <Link href={`/dashboard/crm/company/${d.company_id}`}>{d.company_name}</Link> : '-'}</dd></div>
          {d.deal_id && <div><dt>Deal</dt><dd><Link href={`/dashboard/crm/deal/${d.deal_id}`}>{d.deal_title}</Link>{d.deal_value ? ` · ${money(d.deal_value)}` : ''}</dd></div>}
          <div><dt>Onboarding manager</dt><dd>{d.owner_name || 'No one yet'}</dd></div>
          {Object.entries(d.roles_named).filter(([r]) => r !== 'onboarding_manager').map(([r, n]) => <div key={r}><dt>{ROLES[r] || r}</dt><dd>{n}</dd></div>)}
          {d.status === 'handed_over' && <div><dt>Handed over to</dt><dd>{d.account_manager_name} on {day(d.handed_over_at)}{d.nps !== null ? ` · NPS ${d.nps}` : ''}</dd></div>}
        </dl>
        {d.status === 'handed_over' && (d.nps_comment || d.handover_note) && <p className={g.text}>{[d.nps_comment && `Customer said: ${d.nps_comment}`, d.handover_note].filter(Boolean).join('\n')}</p>}
      </div>

      {overdue.length > 0 && (
        <div className={g.section}>
          <h4>Overdue<span className="muted small">{overdue.length}</span></h4>
          <ul className={g.list}>
            {overdue.map((t) => (
              <li key={t.id}>
                <div className={g.grow}><strong>{t.title}</strong><span className="muted small">{phaseLabel(t.phase)} · {ROLES[t.owner_role || ''] || 'Team'}{t.assignee_names.length ? `, ${t.assignee_names.join(', ')}` : ''}</span></div>
                <span className={`small ${g.bad}`}>{dueText(t.due_date)}</span>
              </li>
            ))}
          </ul>
        </div>
      )}

      <div className={g.section}>
        <h4>Blockers<span>{editable && <button className="small" onClick={() => setModal('blocker')}>Add blocker</button>}</span></h4>
        {d.blockers.length === 0 ? <span className="muted small">Nothing is holding this plan up.</span> : (
          <ul className={g.list}>
            {[...openBlockers, ...d.blockers.filter((b) => b.resolved_at)].map((b) => (
              <li key={b.id}>
                <div className={g.grow}>
                  <strong className={b.resolved_at ? 'muted' : ''}>{b.title}</strong>
                  <span className="muted small">{b.resolved_at ? `Resolved ${day(b.resolved_at)}${b.resolution ? `: ${b.resolution}` : ''}` : `Waiting on ${WAITING[b.waiting_on].toLowerCase()} since ${day(b.raised_at)}${b.task_title ? ` · ${b.task_title}` : ''}`}</span>
                  {b.detail && !b.resolved_at && <span className="muted small">{b.detail}</span>}
                </div>
                {editable && <div className={g.actions}>
                  <button className="small" disabled={busy} onClick={() => resolve(b, !b.resolved_at)}>{b.resolved_at ? 'Reopen' : 'Resolve'}</button>
                  <button className="small" disabled={busy} aria-label="Delete blocker" onClick={() => { if (confirmDelete('this blocker')) run(async () => { try { await rpc('projects', 'onboarding_delete', { p_kind: 'blocker', p_id: b.id }); refresh(); } catch (err: any) { toast.error(err.message); } }); }}>Delete</button>
                </div>}
              </li>
            ))}
          </ul>
        )}
      </div>

      <div className={g.section}>
        <h4>Tasks<span>{editable && <button className="small" onClick={() => setModal('task')}>Add task</button>}</span></h4>
        <span className="muted small">Tick a task when it is done. Tasks marked Customer can see show in the customer portal and on the share link.</span>
        {PHASES.map((ph) => {
          const tasks = d.tasks.filter((t) => t.phase === ph.id);
          if (!tasks.length) return null;
          const meta = d.phases.find((x) => x.phase === ph.id);
          return (
            <div key={ph.id} className={s.phase}>
              <h5>{ph.label}<span className="muted small">{tasks.filter((t) => t.done).length} of {tasks.length}{meta?.due_date ? ` · by ${day(meta.due_date)}` : ''}{meta?.reached_at ? ' · reached' : ''}</span></h5>
              {tasks.map((t) => (
                <div key={t.id} className={s.task}>
                  <input type="checkbox" aria-label={`Done: ${t.title}`} checked={t.done} disabled={!editable || busy} onChange={(e) => changeTask(t, { done: e.target.checked })} />
                  <div>
                    <span className={t.done ? s.done : ''}>{t.title}</span>
                    <div className="muted small">
                      {ROLES[t.owner_role || ''] || 'Team'}{t.assignee_names.length ? `: ${t.assignee_names.join(', ')}` : t.owner_role === 'customer' ? '' : ', not assigned'}
                      {' · '}<span className={t.overdue ? g.bad : ''}>{t.done ? 'Done' : dueText(t.due_date)}</span>
                    </div>
                  </div>
                  {editable ? (
                    <div className={s.taskTools}>
                      <button type="button" className={s.iconBtn} aria-pressed={t.customer_visible} disabled={busy} title="Show this task to the customer"
                        onClick={() => changeTask(t, { customer_visible: !t.customer_visible }, t.customer_visible ? 'Hidden from the customer' : 'Shown to the customer')}>
                        {t.customer_visible ? 'Customer can see' : 'Internal'}
                      </button>
                      <select aria-label={`Assign ${t.title}`} value={t.assignees[0] || ''} disabled={busy || t.owner_role === 'customer'} onChange={(e) => changeTask(t, { assignee_id: e.target.value || null })} style={{ maxWidth: 130 }}>
                        <option value="">No one</option>
                        {people.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
                      </select>
                    </div>
                  ) : <span className="muted small">{t.customer_visible ? 'Customer can see' : 'Internal'}</span>}
                </div>
              ))}
            </div>
          );
        })}
      </div>

      {manage && (
        <div className={g.section}>
          <h4>Customer view</h4>
          <span className="muted small">Customers with a portal login see this plan under Onboarding in the portal. For anyone else, share a read-only link. Only customer-visible tasks and phases are shown, never internal tasks or names.</span>
          {d.share_token ? (
            <div className={s.share}>
              <input readOnly value={link} aria-label="Share link" onFocus={(e) => e.target.select()} />
              <button className="small" onClick={() => { navigator.clipboard?.writeText(link); toast.success('Link copied'); }}>Copy</button>
              <button className="small" disabled={busy} onClick={() => share(true)}>New link</button>
              <button className="small" disabled={busy} onClick={() => share(false)}>Turn off</button>
            </div>
          ) : <div><button className="small" disabled={busy || d.status === 'cancelled'} onClick={() => share(true)}>Make a share link</button></div>}
          <span className="muted small">{st.visible_tasks} of {st.tasks_total} tasks are visible to the customer.</span>
        </div>
      )}

      {modal === 'settings' && <PlanSettings plan={d} people={people} onClose={() => setModal(null)} onSaved={() => { setModal(null); refresh(); }} onDeleted={onDeleted} />}
      {modal === 'golive' && <GoLiveForm plan={d} onClose={() => setModal(null)} onDone={() => { setModal(null); refresh(); }} />}
      {modal === 'handover' && <HandoverForm plan={d} people={people} onClose={() => setModal(null)} onDone={() => { setModal(null); refresh(); }} />}
      {modal === 'blocker' && <BlockerForm plan={d} onClose={() => setModal(null)} onDone={() => { setModal(null); refresh(); }} />}
      {modal === 'task' && <TaskForm plan={d} onClose={() => setModal(null)} onDone={() => { setModal(null); refresh(); }} />}
    </div>
  );
}

function PlanSettings({ plan, people, onClose, onSaved, onDeleted }: { plan: Detail; people: Person[]; onClose: () => void; onSaved: () => void; onDeleted: () => void }) {
  const [form, setForm] = useState({ name: plan.name, target_go_live: plan.target_go_live, shift_tasks: false, owner_id: plan.owner_id || '', account_manager_id: plan.account_manager_id || '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const moved = form.target_go_live !== plan.target_go_live;
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'onboarding_save', { p_id: plan.id, p_data: { ...form, owner_id: form.owner_id || null, account_manager_id: form.account_manager_id || null } });
        toast.success('Plan saved');
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  const cancel = async () => {
    if (!(await confirmDialog('Cancel this onboarding? Its tasks stay, and you can reopen it later.'))) return;
    run(async () => {
      try { await rpc('projects', 'onboarding_save', { p_id: plan.id, p_data: { status: 'cancelled' } }); toast.success('Plan cancelled'); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!confirmDelete(`${plan.name}, its project and all its tasks`)) return;
    run(async () => {
      try { await rpc('projects', 'onboarding_delete', { p_kind: 'plan', p_id: plan.id }); toast.success('Plan deleted'); onDeleted(); } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Edit plan" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Name<input required maxLength={200} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
        <div className="form-grid">
          <label>Target go-live<input type="date" required min={plan.start_date} value={form.target_go_live} onChange={(e) => setForm({ ...form, target_go_live: e.target.value })} disabled={plan.status !== 'active'} /></label>
          <PersonSelect people={people} value={form.owner_id} onChange={(v) => setForm({ ...form, owner_id: v })} label="Onboarding manager" />
          <PersonSelect people={people} value={form.account_manager_id} onChange={(v) => setForm({ ...form, account_manager_id: v })} label="Account manager after go-live" />
        </div>
        {moved && <label className={g.check}><input type="checkbox" checked={form.shift_tasks} onChange={(e) => setForm({ ...form, shift_tasks: e.target.checked })} /> Move open task dates by the same number of days</label>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {plan.status === 'active' && <button type="button" disabled={busy} onClick={cancel} style={{ marginRight: 'auto' }}>Cancel onboarding</button>}
          {plan.status === 'cancelled' && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Close</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

function GoLiveForm({ plan, onClose, onDone }: { plan: Detail; onClose: () => void; onDone: () => void }) {
  const [date, setDate] = useState(todayIso());
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const open = plan.tasks.filter((t) => !t.done && t.phase !== 'review').length;
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const p = await rpc<Plan>('projects', 'onboarding_go_live', { p_id: plan.id, p_date: date });
        toast.success('Customer is live', { detail: `${p.stats.days_to_live} days from kickoff. Hand over when the review is done.` });
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Mark go-live" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Went live on<input type="date" required min={plan.start_date} max={todayIso()} value={date} onChange={(e) => setDate(e.target.value)} /></label>
        {open > 0 && <p className="notice" style={{ margin: 0 }}>{open} {open === 1 ? 'task' : 'tasks'} before review {open === 1 ? 'is' : 'are'} still open. You can still go live and finish them after.</p>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Mark live</button></div>
      </form>
    </Modal>
  );
}

function HandoverForm({ plan, people, onClose, onDone }: { plan: Detail; people: Person[]; onClose: () => void; onDone: () => void }) {
  const [form, setForm] = useState({ account_manager_id: plan.account_manager_id || plan.roles.account_owner || '', nps: '', nps_comment: '', note: '', set_company_owner: true });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'onboarding_handover', { p_id: plan.id, p_data: { ...form, nps: form.nps === '' ? null : form.nps } });
        toast.success('Handed over to account management');
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Hand over to account management" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <PersonSelect people={people} value={form.account_manager_id} onChange={(v) => setForm({ ...form, account_manager_id: v })} label="Account manager" allowNone={false} />
        <label>Onboarding NPS: how likely is the customer to recommend you, 0 to 10
          <select value={form.nps} onChange={(e) => setForm({ ...form, nps: e.target.value })}>
            <option value="">Not asked yet</option>
            {Array.from({ length: 11 }, (_, i) => <option key={i} value={String(10 - i)}>{10 - i}</option>)}
          </select>
        </label>
        <label>What the customer said (optional)<textarea maxLength={2000} value={form.nps_comment} onChange={(e) => setForm({ ...form, nps_comment: e.target.value })} /></label>
        <label>Handover note for the account manager<textarea maxLength={2000} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} placeholder="Goals agreed, who to talk to, anything still open" /></label>
        {plan.company_id && <label className={g.check}><input type="checkbox" checked={form.set_company_owner} onChange={(e) => setForm({ ...form, set_company_owner: e.target.checked })} /> Make them the owner of {plan.company_name} in CRM</label>}
        <p className="muted small" style={{ margin: 0 }}>Time to go-live is recorded as {plan.stats.days_to_live} days. The project is marked done.</p>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || !form.account_manager_id}>Hand over</button></div>
      </form>
    </Modal>
  );
}

function BlockerForm({ plan, onClose, onDone }: { plan: Detail; onClose: () => void; onDone: () => void }) {
  const [form, setForm] = useState({ title: '', detail: '', waiting_on: 'customer', task_id: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'onboarding_blocker', { p_id: null, p_data: { ...form, onboarding_id: plan.id, task_id: form.task_id || null } });
        toast.success('Blocker added');
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Add blocker" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>What is blocking the plan<input required maxLength={300} value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} placeholder="For example: waiting for the customer’s product list" /></label>
        <div className="form-grid">
          <label>Waiting on<select value={form.waiting_on} onChange={(e) => setForm({ ...form, waiting_on: e.target.value })}>{Object.entries(WAITING).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Task (optional)<select value={form.task_id} onChange={(e) => setForm({ ...form, task_id: e.target.value })}><option value="">None</option>{plan.tasks.filter((t) => !t.done).map((t) => <option key={t.id} value={t.id}>{t.title}</option>)}</select></label>
        </div>
        <label>Detail (optional)<textarea maxLength={2000} value={form.detail} onChange={(e) => setForm({ ...form, detail: e.target.value })} /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Add</button></div>
      </form>
    </Modal>
  );
}

function TaskForm({ plan, onClose, onDone }: { plan: Detail; onClose: () => void; onDone: () => void }) {
  const [form, setForm] = useState({ title: '', phase: plan.stats.phase || 'kickoff', owner_role: 'onboarding_manager', due_date: '', customer_visible: false });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'onboarding_task', { p_id: null, p_data: { ...form, onboarding_id: plan.id, due_date: form.due_date || null } });
        toast.success('Task added');
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Add task" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Task<input required maxLength={300} value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} /></label>
        <div className="form-grid">
          <label>Phase<select value={form.phase} onChange={(e) => setForm({ ...form, phase: e.target.value })}>{PHASES.map((p) => <option key={p.id} value={p.id}>{p.label}</option>)}</select></label>
          <label>Owner<select value={form.owner_role} onChange={(e) => setForm({ ...form, owner_role: e.target.value })}>{Object.entries(ROLES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Due<input type="date" value={form.due_date} onChange={(e) => setForm({ ...form, due_date: e.target.value })} /></label>
        </div>
        <label className={g.check}><input type="checkbox" checked={form.customer_visible} onChange={(e) => setForm({ ...form, customer_visible: e.target.checked })} /> The customer can see this task</label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Add</button></div>
      </form>
    </Modal>
  );
}

// ------------------------------------------------------------------ templates
function Templates({ data, onChanged }: { data: Overview; onChanged: () => void }) {
  const [editing, setEditing] = useState<Template | 'new' | null>(null);
  const { busy, run } = useSubmit();
  const manager = data.is_manager;
  const starter = () => run(async () => {
    try { await rpc('projects', 'onboarding_template_starter'); toast.success('Standard template added', { detail: 'Change the tasks to fit how you onboard.' }); onChanged(); } catch (err: any) { toast.error('Couldn’t add it', { detail: err.message }); }
  });
  return (
    <div className="card table-wrap">
      {data.templates.length === 0 ? (
        <EmptyState icon="docs" title="No templates yet" line="Start with the standard template: kickoff, setup, data import, training, go-live and review, sixteen tasks over 30 days."
          action={manager ? { label: 'Add the standard template', onClick: starter } : undefined} />
      ) : (
        <>
          {manager && <div className={g.actions} style={{ justifyContent: 'flex-end', marginBottom: 8 }}><button className="small" disabled={busy} onClick={starter}>Add the standard template</button><button className="small primary" onClick={() => setEditing('new')}>New template</button></div>}
          <table>
            <thead><tr><th>Template</th><th className="num">Tasks</th><th className="num">Days to go-live</th><th>Starts when won</th><th className="num">Active plans</th></tr></thead>
            <tbody>
              {data.templates.map((t) => (
                <tr key={t.id} {...(manager ? openRow(() => setEditing(t)) : {})}>
                  <td className="wrap"><strong>{t.name}</strong>{t.archived && <> <Pill tone="muted">Archived</Pill></>}{t.description && <div className="muted small">{t.description}</div>}</td>
                  <td className="num">{t.tasks.length}<div className="muted small">{t.tasks.filter((x) => x.customer_visible).length} customer can see</div></td>
                  <td className="num">{t.target_days}</td>
                  <td>{t.auto_start ? <Pill tone="good">Yes</Pill> : <span className="muted">No</span>}</td>
                  <td className="num">{t.in_use}</td>
                </tr>
              ))}
            </tbody>
          </table>
          {!manager && <p className="muted small">Owners and admins set up templates.</p>}
        </>
      )}
      {editing && <TemplateForm template={editing === 'new' ? null : editing} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); onChanged(); }} />}
    </div>
  );
}

function TemplateForm({ template, onClose, onSaved }: { template: Template | null; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ name: template?.name || '', description: template?.description || '', target_days: String(template?.target_days ?? 30), auto_start: template?.auto_start || false, archived: template?.archived || false });
  const [tasks, setTasks] = useState<TemplateTask[]>(template?.tasks.map((t) => ({ ...t })) || [{ phase: 'kickoff', title: 'Kickoff call', owner_role: 'onboarding_manager', due_day: 2, customer_visible: true }]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const setTask = (i: number, k: keyof TemplateTask, v: any) => setTasks((now) => now.map((t, j) => (j === i ? { ...t, [k]: v } : t)));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'onboarding_template_save', { p_id: template?.id || null, p_data: { ...form, target_days: Number(form.target_days), tasks: tasks.map((t) => ({ ...t, due_day: Number(t.due_day) || 0 })) } });
        toast.success('Template saved', { detail: 'New plans use it. Plans already started keep their own tasks.' });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!template || !confirmDelete(`the ${template.name} template. Plans already started keep their tasks`)) return;
    run(async () => {
      try { await rpc('projects', 'onboarding_delete', { p_kind: 'template', p_id: template.id }); toast.success('Template deleted'); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={template ? 'Edit template' : 'New template'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Name<input required maxLength={120} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
          <label>Days from kickoff to go-live<input type="number" required min={1} max={365} value={form.target_days} onChange={(e) => setForm({ ...form, target_days: e.target.value })} /></label>
        </div>
        <label>Description<input maxLength={2000} value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} /></label>
        <label className={g.check}><input type="checkbox" checked={form.auto_start} disabled={form.archived} onChange={(e) => setForm({ ...form, auto_start: e.target.checked })} /> Start a plan from this template when a deal is won</label>
        {template && <label className={g.check}><input type="checkbox" checked={form.archived} onChange={(e) => setForm({ ...form, archived: e.target.checked, auto_start: e.target.checked ? false : form.auto_start })} /> Archived (not offered for new plans)</label>}
        <div>
          <strong className="small">Tasks</strong>
          <p className="muted small" style={{ margin: '2px 0 8px' }}>Due day counts from kickoff. Days up to go-live stretch to fit each plan’s go-live date.</p>
          <div className={`${s.tplRow} ${s.tplHead}`}><span>Phase</span><span>Task</span><span>Owner</span><span>Day</span><span>Customer sees</span><span /></div>
          {tasks.map((t, i) => (
            <div key={i} className={s.tplRow} style={{ marginBottom: 6 }}>
              <select aria-label="Phase" value={t.phase} onChange={(e) => setTask(i, 'phase', e.target.value)}>{PHASES.map((p) => <option key={p.id} value={p.id}>{p.label}</option>)}</select>
              <input aria-label="Task" required maxLength={300} value={t.title} onChange={(e) => setTask(i, 'title', e.target.value)} />
              <select aria-label="Owner" value={t.owner_role} onChange={(e) => setTask(i, 'owner_role', e.target.value)}>{Object.entries(ROLES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select>
              <input aria-label="Due day" type="number" min={0} max={365} value={t.due_day} onChange={(e) => setTask(i, 'due_day', e.target.value)} />
              <label className={g.check} style={{ display: 'flex' }}><input type="checkbox" checked={t.customer_visible} onChange={(e) => setTask(i, 'customer_visible', e.target.checked)} /><span className="sr-only">Customer can see</span></label>
              <button type="button" className="small" aria-label={`Remove ${t.title || 'task'}`} onClick={() => setTasks((now) => now.filter((_, j) => j !== i))}>Remove</button>
            </div>
          ))}
          <button type="button" className="small" disabled={tasks.length >= 100}
            onClick={() => setTasks((now) => [...now, { phase: now[now.length - 1]?.phase || 'kickoff', title: '', owner_role: 'onboarding_manager', due_day: Number(now[now.length - 1]?.due_day || 0), customer_visible: false }])}>Add task</button>
        </div>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {template && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || tasks.length === 0}>Save</button>
        </div>
      </form>
    </Modal>
  );
}
