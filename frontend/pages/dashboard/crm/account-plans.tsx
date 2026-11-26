import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, ReactNode, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import { ContactForm, DealForm } from '@/components/CrmForms';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { api, formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/account-plans.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function AccountPlansPage() {
  return <AppShell><AccountPlans /></AppShell>;
}

// ------------------------------------------------------------ labels
const TIERS: Record<string, string> = { strategic: 'Strategic', key: 'Key', growth: 'Growth' };
const STATUSES: Record<string, string> = { draft: 'Draft', active: 'Active', closed: 'Closed' };
const RAG: Record<string, string> = { green: 'Green: on track', amber: 'Amber: some concerns', red: 'Red: at risk' };
const RAG_SHORT: Record<string, string> = { green: 'Green', amber: 'Amber', red: 'Red' };
const RAG_BADGE: Record<string, string> = { green: 'paid', amber: 'waiting', red: 'overdue' };
const ROLES: Record<string, string> = { decision_maker: 'Decision maker', influencer: 'Influencer', champion: 'Champion', blocker: 'Blocker', user: 'User' };
const ATTITUDES: Record<string, string> = { supporter: 'Supporter', neutral: 'Neutral', detractor: 'Detractor' };
const ATTITUDE_BADGE: Record<string, string> = { supporter: 'paid', neutral: '', detractor: 'overdue' };
const OBJ_STATUS: Record<string, string> = { on_track: 'On track', at_risk: 'At risk', achieved: 'Achieved', missed: 'Missed' };
const OBJ_BADGE: Record<string, string> = { on_track: 'active', at_risk: 'waiting', achieved: 'paid', missed: 'overdue' };
const LEVELS: Record<string, string> = { low: 'Low', medium: 'Medium', high: 'High' };
const OPP_STATE: Record<string, string> = { idea: 'Idea', open: 'Deal open', won: 'Won', lost: 'Lost', dropped: 'Dropped' };
const OPP_BADGE: Record<string, string> = { idea: 'new', open: 'open', won: 'won', lost: 'lost', dropped: '' };
const REVIEW_STATE: Record<string, { label: string; badge: string }> = {
  late: { label: 'Review late', badge: 'overdue' }, due: { label: 'Review due', badge: 'due' }, ok: { label: '', badge: '' }, none: { label: '', badge: '' }
};

const TABS = [
  { id: 'overview', name: 'Overview' },
  { id: 'objectives', name: 'Objectives' },
  { id: 'stakeholders', name: 'Stakeholders' },
  { id: 'opportunities', name: 'Opportunities' },
  { id: 'risks', name: 'Risks' },
  { id: 'actions', name: 'Action plan' },
  { id: 'reviews', name: 'Reviews' },
  { id: 'summary', name: 'One-page summary' }
];

const num = (value: any) => (value === null || value === undefined || value === '' ? null : Number(value));
const pct = (actual: number, target: number | null) => (target && target > 0 ? Math.round((actual / target) * 100) : null);
const yearStart = () => `${today().slice(0, 4)}-01-01`;
const yearEnd = () => `${today().slice(0, 4)}-12-31`;

type Person = { id: string; name: string; email: string; role: string; is_me: boolean };

// ------------------------------------------------------------ small pieces
function RagBadge({ rag }: { rag?: string | null }) {
  if (!rag) return <span className="muted">Not set</span>;
  return <span className={`badge ${RAG_BADGE[rag]}`}>{RAG_SHORT[rag]}</span>;
}

function Meter({ actual, target }: { actual: number; target: number | null }) {
  const p = pct(actual, target);
  return (
    <div className={styles.meter}>
      <span className={styles.meterLine}>{money(actual)}{target ? ` of ${money(target)}` : ''}</span>
      {p !== null && (
        <div className={styles.meterBar} role="img" aria-label={`${p}% of target`}>
          <div className={`${styles.meterFill} ${p >= 100 ? styles.good : p < 50 ? styles.warn : ''}`} style={{ width: `${Math.min(100, p)}%` }} />
        </div>
      )}
      {p !== null && <span className={styles.meterLine}>{p}% of target</span>}
    </div>
  );
}

function Strength({ value }: { value: number }) {
  return (
    <span className={styles.dots} role="img" aria-label={`Relationship strength ${value} of 5`}>
      {'●'.repeat(value)}<span className={styles.dotsOff}>{'●'.repeat(5 - value)}</span>
    </span>
  );
}

// A simple form built from a list of fields, used for every part of the plan
type Field = {
  key: string; label: string; type?: 'text' | 'number' | 'date' | 'select' | 'textarea' | 'checkbox';
  options?: [string, string][]; required?: boolean; placeholder?: string; min?: number; max?: number; step?: string; wide?: boolean; hint?: string;
};

function FieldsModal({ title, fields, initial, saveLabel = 'Save', onSave, onClose, children }: {
  title: string; fields: Field[]; initial: Record<string, any>; saveLabel?: string;
  onSave: (values: Record<string, any>) => Promise<void>; onClose: () => void; children?: ReactNode;
}) {
  const [values, setValues] = useState<Record<string, any>>(initial);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: any) => setValues((v) => ({ ...v, [key]: value }));
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setError('');
      try {
        await onSave(values);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const input = (f: Field) => {
    const value = values[f.key] ?? '';
    if (f.type === 'select') {
      return (
        <select required={f.required} value={value} onChange={(e) => set(f.key, e.target.value)}>
          {f.options?.map(([v, l]) => <option key={v} value={v}>{l}</option>)}
        </select>
      );
    }
    if (f.type === 'textarea') return <textarea rows={3} placeholder={f.placeholder} value={value} onChange={(e) => set(f.key, e.target.value)} />;
    if (f.type === 'checkbox') return <input type="checkbox" checked={Boolean(values[f.key])} onChange={(e) => set(f.key, e.target.checked)} />;
    return (
      <input type={f.type || 'text'} required={f.required} placeholder={f.placeholder} min={f.min} max={f.max} step={f.step}
        inputMode={f.type === 'number' ? 'decimal' : undefined} value={value} onChange={(e) => set(f.key, e.target.value)} />
    );
  };
  return (
    <Modal title={title} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        {children}
        <div className="form-grid">
          {fields.filter((f) => !f.wide).map((f) => (
            <label key={f.key}>{f.label}{input(f)}{f.hint && <span className="muted small">{f.hint}</span>}</label>
          ))}
        </div>
        {fields.filter((f) => f.wide).map((f) => (
          <label key={f.key}>{f.label}{input(f)}{f.hint && <span className="muted small">{f.hint}</span>}</label>
        ))}
        <ErrorNotice message={error} />
        <div className="row-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : saveLabel}</button>
        </div>
      </form>
    </Modal>
  );
}

const peopleOptions = (people: Person[], empty = 'Nobody yet'): [string, string][] =>
  [['', empty], ...people.map((p): [string, string] => [p.id, p.is_me ? `${p.name} (me)` : p.name])];

// ------------------------------------------------------------ page
function AccountPlans() {
  const router = useRouter();
  const planId = typeof router.query.plan === 'string' ? router.query.plan : '';
  return planId ? <PlanDetail key={planId} id={planId} /> : <PlanList />;
}

function PlanList() {
  const router = useRouter();
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [filters, setFilters] = useState({ q: '', tier: '', status: 'open', rag: '' });
  const [creating, setCreating] = useState(false);

  const load = async () => {
    try {
      setData(await rpc('crm', 'account_plans_list'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const plans: any[] = data?.plans || [];
  const shown = plans.filter((p) => (!filters.q || `${p.company} ${p.title} ${p.owner || ''}`.toLowerCase().includes(filters.q.toLowerCase()))
    && (!filters.tier || p.tier === filters.tier)
    && (!filters.rag || p.rag === filters.rag)
    && (filters.status === '' || (filters.status === 'open' ? p.status !== 'closed' : p.status === filters.status)));
  const active = plans.filter((p) => p.status === 'active');
  const target = active.reduce((s, p) => s + Number(p.revenue_target || 0), 0);
  const actual = active.reduce((s, p) => s + Number(p.revenue_actual || 0), 0);
  const late = active.filter((p) => p.review_state === 'late').length;
  const due = active.filter((p) => p.review_state === 'due').length;
  const red = active.filter((p) => p.rag === 'red').length;
  const set = (key: string, value: string) => setFilters((f) => ({ ...f, [key]: value }));

  return (
    <div className="stack">
      <CrmNav />
      <div className="page-head">
        <div>
          <h1>Key account plans</h1>
          <p className="muted">A plan for each of your most important customers: goals, the people who decide, where to grow, and a review every quarter.</p>
        </div>
        {data?.can_write && <button className="primary" onClick={() => setCreating(true)}>New plan</button>}
      </div>
      <ErrorNotice message={error} onRetry={load} />

      {data && plans.length > 0 && (
        <div className="stats">
          <Stat label="Active plans" value={active.length} note={`${plans.length} in all`} />
          <Stat label="Revenue vs target" value={money(actual)} note={target ? `${pct(actual, target)}% of ${money(target)}` : 'No targets set'}
            tone={target ? (actual >= target ? 'good' : undefined) : undefined} />
          <Stat label="Reviews due" value={late + due} tone={late ? 'bad' : due ? 'warn' : 'good'} note={late ? `${late} late` : due ? 'In the next 7 days' : 'Nothing waiting'} />
          <Stat label="Red accounts" value={red} tone={red ? 'bad' : 'good'} note={red ? 'Look at these first' : 'None at risk'} />
        </div>
      )}

      {data && plans.length > 0 && (
        <div className="card">
          <div className="form-grid">
            <label>Search<input type="search" placeholder="Company, plan or owner" value={filters.q} onChange={(e) => set('q', e.target.value)} /></label>
            <label>Tier
              <select value={filters.tier} onChange={(e) => set('tier', e.target.value)}>
                <option value="">All tiers</option>
                {Object.entries(TIERS).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
              </select>
            </label>
            <label>Status
              <select value={filters.status} onChange={(e) => set('status', e.target.value)}>
                <option value="open">Draft and active</option>
                <option value="">All</option>
                {Object.entries(STATUSES).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
              </select>
            </label>
            <label>RAG
              <select value={filters.rag} onChange={(e) => set('rag', e.target.value)}>
                <option value="">Any</option>
                {Object.entries(RAG_SHORT).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
              </select>
            </label>
          </div>
        </div>
      )}

      {!data && !error ? <SkeletonTable rows={5} columns={6} /> : data && (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Account</th><th>Tier</th><th>Owner</th><th>RAG</th><th>Revenue vs target</th><th>Next review</th></tr></thead>
            <tbody>
              {shown.length === 0 && (
                <tr><td colSpan={6}>
                  {plans.length
                    ? <EmptyState compact icon="search" title="No plans match" line="Try different filters." />
                    : <EmptyState compact icon="deal" title="No account plans yet" line="Start with your biggest customer: set a revenue target, map the people and plan the next quarter."
                      action={data.can_write ? { label: 'New plan', onClick: () => setCreating(true) } : undefined} />}
                </td></tr>
              )}
              {shown.map((p) => (
                <tr key={p.id}>
                  <td className="wrap">
                    <Link href={`/dashboard/crm/account-plans?plan=${p.id}`}><strong>{p.company}</strong></Link>
                    <div className="muted small">{p.title} · {formatDate(p.period_start)} to {formatDate(p.period_end)}{p.status !== 'active' ? ` · ${STATUSES[p.status]}` : ''}</div>
                  </td>
                  <td>{TIERS[p.tier]}</td>
                  <td className="wrap">{p.owner || '—'}</td>
                  <td><RagBadge rag={p.rag} /></td>
                  <td><Meter actual={Number(p.revenue_actual || 0)} target={num(p.revenue_target)} /></td>
                  <td>
                    {p.next_review_on ? formatDate(p.next_review_on) : '—'}
                    {REVIEW_STATE[p.review_state]?.label && <div><span className={`badge ${REVIEW_STATE[p.review_state].badge}`}>{REVIEW_STATE[p.review_state].label}</span></div>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {creating && data && (
        <PlanForm companies={data.companies} people={data.people} me={data.me} onClose={() => setCreating(false)}
          onSaved={async (id) => { toast.success('Plan created'); router.push(`/dashboard/crm/account-plans?plan=${id}`); }} />
      )}
    </div>
  );
}

function PlanForm({ plan, companies, people, me, onClose, onSaved }: {
  plan?: any; companies: any[]; people: Person[]; me?: string; onClose: () => void; onSaved: (id: string) => Promise<void> | void;
}) {
  const fields: Field[] = [
    ...(plan ? [] : [{ key: 'company_id', label: 'Company', type: 'select' as const, required: true,
      options: [['', 'Choose a company'], ...companies.map((c): [string, string] => [c.id, c.name])] as [string, string][] }]),
    { key: 'title', label: 'Plan name', placeholder: 'Left blank: company name and year' },
    { key: 'tier', label: 'Tier', type: 'select', options: Object.entries(TIERS) },
    { key: 'owner_id', label: 'Plan owner', type: 'select', options: peopleOptions(people, 'Choose') },
    { key: 'period_start', label: 'Starts', type: 'date', required: true },
    { key: 'period_end', label: 'Ends', type: 'date', required: true },
    { key: 'status', label: 'Status', type: 'select', options: Object.entries(STATUSES) },
    { key: 'review_every_months', label: 'Review every (months)', type: 'number', min: 1, max: 12, step: '1' },
    { key: 'next_review_on', label: 'Next review', type: 'date' },
    { key: 'revenue_target', label: 'Revenue target', type: 'number', min: 0, step: '0.01', hint: 'Actual comes from invoices sent in the period' },
    { key: 'wallet_estimate', label: 'Their total spend in our area (estimate)', type: 'number', min: 0, step: '0.01', hint: 'Used for share of wallet' },
    { key: 'share_target', label: 'Share of wallet target (%)', type: 'number', min: 0, max: 100, step: '0.1' },
    { key: 'cross_sell', label: 'Products to cross-sell', placeholder: 'Comma separated, for example Payroll, Inventory', wide: true },
    { key: 'relationship_summary', label: 'Relationship summary', type: 'textarea', placeholder: 'How long they have been a customer, what they buy, how the relationship feels', wide: true },
    { key: 'business_goals', label: 'Their business goals', type: 'textarea', placeholder: 'What the customer is trying to achieve this year', wide: true }
  ];
  const initial = plan
    ? { ...plan, cross_sell: (plan.cross_sell || []).join(', ') }
    : { company_id: '', title: '', tier: 'key', owner_id: me || '', period_start: yearStart(), period_end: yearEnd(), status: 'active', review_every_months: 3,
      next_review_on: '', revenue_target: '', wallet_estimate: '', share_target: '', cross_sell: '', relationship_summary: '', business_goals: '' };
  return (
    <FieldsModal title={plan ? `Edit ${plan.title}` : 'New key account plan'} fields={fields} initial={initial} saveLabel={plan ? 'Save changes' : 'Create plan'}
      onClose={onClose}
      onSave={async (v) => {
        const data: any = {};
        for (const f of fields) data[f.key] = v[f.key] ?? '';
        data.cross_sell = String(v.cross_sell || '').split(',').map((s) => s.trim()).filter(Boolean);
        data.review_every_months = String(v.review_every_months || 3);
        const id = await rpc<string>('crm', 'save_account_plan', { p_plan: plan?.id || null, p_data: data });
        await onSaved(id);
      }}>
      {!plan && companies.length === 0 && <p className="muted">Add the customer as a company in CRM first. <Link href="/dashboard/crm/companies">Go to companies</Link></p>}
    </FieldsModal>
  );
}

// ------------------------------------------------------------ detail
function PlanDetail({ id }: { id: string }) {
  const router = useRouter();
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState('overview');
  const [form, setForm] = useState<{ kind: string; item?: any } | null>(null);
  const [lists, setLists] = useState<{ companies: any[] } | null>(null);

  const load = async () => {
    try {
      setData(await rpc('crm', 'account_plan_detail', { p_plan: id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, [id]);

  const people: Person[] = data?.people || [];
  const can = Boolean(data?.can_write);
  const plan = data?.plan;
  const rev = data?.revenue;

  const saveItem = async (kind: string, item: any | undefined, values: Record<string, any>) => {
    await rpc('crm', 'save_account_plan_item', { p_plan: id, p_kind: kind, p_id: item?.id || null, p_data: values });
    toast.success(item?.id ? 'Saved' : 'Added');
    await load();
  };
  const remove = async (kind: string, itemId: string, what: string, extra = '') => {
    if (!(await confirmDialog(`Remove ${what} from this plan?${extra}`))) return;
    try {
      await rpc('crm', 'delete_account_plan_record', { p_kind: kind, p_id: itemId });
      toast.success('Removed');
      await load();
    } catch (err: any) {
      toast.error('Could not remove it', { detail: err.message });
    }
  };
  const deletePlan = async () => {
    if (!(await confirmDialog(`Delete ${plan.title}? Its objectives, stakeholder map, risks and reviews go too. The company, contacts, deals and tasks stay in CRM. This can't be undone.`))) return;
    try {
      await rpc('crm', 'delete_account_plan_record', { p_kind: 'plan', p_id: id });
      toast.success('Plan deleted');
      router.push('/dashboard/crm/account-plans');
    } catch (err: any) {
      toast.error('Could not delete the plan', { detail: err.message });
    }
  };
  const openEdit = async () => {
    if (!lists) {
      try { setLists({ companies: (await rpc('crm', 'account_plans_list')).companies }); } catch { setLists({ companies: [] }); }
    }
    setForm({ kind: 'plan' });
  };
  const toggleTask = async (action: any) => {
    try {
      await api.put(`/api/crm/activities/${action.activity_id}/done`, { done: !action.done_at });
      await load();
    } catch (err: any) {
      toast.error('Could not update the task', { detail: err.message });
    }
  };
  const addDealToPlan = async (deal: any) => {
    try {
      await saveItem('opportunity', undefined, { deal_id: deal.id, title: deal.title });
    } catch (err: any) {
      toast.error('Could not add the deal', { detail: err.message });
    }
  };

  if (!data) {
    return (
      <div className="stack">
        <CrmNav />
        <p><Link href="/dashboard/crm/account-plans">‹ All account plans</Link></p>
        <ErrorNotice message={error} onRetry={load} />
        {!error && <SkeletonTable rows={4} columns={4} />}
      </div>
    );
  }

  const stakeholders: any[] = data.stakeholders;
  const decisionMakers = stakeholders.filter((s) => s.role === 'decision_maker');
  const openRisks = data.risks.filter((r: any) => r.status === 'open');
  const pipeline = data.deals.filter((d: any) => d.kind === 'open').reduce((s: number, d: any) => s + Number(d.value || 0), 0);
  const ideas = data.opportunities.filter((o: any) => o.state === 'idea').reduce((s: number, o: any) => s + Number(o.estimated_value || 0), 0);
  const rs = REVIEW_STATE[plan.review_state];

  return (
    <div className="stack">
      <div className="no-print"><CrmNav /></div>
      <p className="no-print"><Link href="/dashboard/crm/account-plans">‹ All account plans</Link></p>
      <ErrorNotice message={error} onRetry={load} />

      <div className="page-head no-print">
        <div>
          <h1>{data.company.name}</h1>
          <p className="muted">
            {plan.title} · {TIERS[plan.tier]} account · {formatDate(plan.period_start)} to {formatDate(plan.period_end)} · Owner: {plan.owner || 'nobody yet'}
            {plan.status !== 'active' && ` · ${STATUSES[plan.status]}`}
          </p>
          <p><RagBadge rag={plan.rag} /> {rs?.label && <span className={`badge ${rs.badge}`}>{rs.label}</span>} <Link href={`/dashboard/crm/company/${data.company.id}`}>Open the company</Link></p>
        </div>
        <div className="row-actions">
          {can && <button onClick={openEdit}>Edit plan</button>}
          {data.can_delete && <button className="danger ghost" onClick={deletePlan}>Delete</button>}
          {can && <button className="primary" onClick={() => setForm({ kind: 'review' })}>Record a review</button>}
        </div>
      </div>

      {rs?.label && can && (
        <div className="card no-print" role="note">
          <strong>{plan.review_state === 'late' ? 'The quarterly review is late.' : 'A quarterly review is coming up.'}</strong>{' '}
          It was planned for {formatDate(plan.next_review_on)}. Record it when it has happened and the next date is set for you.{' '}
          <button type="button" onClick={() => setForm({ kind: 'review' })}>Record a review</button>
        </div>
      )}

      <div className="stats no-print">
        <Stat label="Revenue this period" value={money(rev.actual)} note={rev.target ? `${pct(Number(rev.actual), Number(rev.target))}% of ${money(rev.target)} target` : 'No target set'}
          tone={rev.target && Number(rev.actual) >= Number(rev.target) ? 'good' : undefined} />
        <Stat label="Share of wallet" value={rev.share !== null && rev.share !== undefined ? `${rev.share}%` : '—'}
          note={rev.share_target ? `Target ${rev.share_target}%` : rev.wallet ? `Of ${money(rev.wallet)} estimated spend` : 'Add their estimated spend'} />
        <Stat label="Open pipeline" value={money(pipeline)} note={ideas ? `Plus ${money(ideas)} in ideas` : `${data.deals.filter((d: any) => d.kind === 'open').length} open deals`} />
        <Stat label="Open risks" value={openRisks.length} tone={openRisks.some((r: any) => r.impact === 'high') ? 'bad' : openRisks.length ? 'warn' : 'good'} />
      </div>

      <div className={`tabs no-print ${styles.tabs}`} role="group" aria-label="Plan sections">
        {TABS.map((t) => (
          <button key={t.id} type="button" className={tab === t.id ? 'active' : ''} aria-pressed={tab === t.id} onClick={() => setTab(t.id)}>{t.name}</button>
        ))}
      </div>

      {tab === 'overview' && (
        <div className={styles.grid2}>
          <section className={`card ${styles.block}`}>
            <h2>Relationship</h2>
            {plan.relationship_summary ? <p className={styles.prose}>{plan.relationship_summary}</p> : <p className="muted">No summary yet. Edit the plan to add one.</p>}
          </section>
          <section className={`card ${styles.block}`}>
            <h2>Their business goals</h2>
            {plan.business_goals ? <p className={styles.prose}>{plan.business_goals}</p> : <p className="muted">What is the customer trying to achieve? Edit the plan to add it.</p>}
          </section>
          <section className={`card ${styles.block}`}>
            <h2>Revenue by quarter</h2>
            {!data.company.linked_to_accounts && <p className="muted small">This company is not linked to an accounting customer yet, so no invoices count. Link it on the company record.</p>}
            <div className={styles.quarters}>
              {rev.quarters.map((q: any, i: number) => (
                <div key={q.from} className={styles.quarter}>
                  <span className="muted small">Q{i + 1} · {formatDate(q.from)}</span>
                  <strong>{money(q.actual)}</strong>
                </div>
              ))}
            </div>
            <p className="muted small">Same period last year: {money(rev.last_year)}. Counts invoices sent, part paid or paid.</p>
          </section>
          <section className={`card ${styles.block}`}>
            <h2>Products to cross-sell</h2>
            {plan.cross_sell?.length
              ? <div className={styles.chips}>{plan.cross_sell.map((c: string) => <span key={c} className={styles.chip}>{c}</span>)}</div>
              : <p className="muted">None listed yet.</p>}
            <h3 style={{ marginTop: 16 }}>Decision makers</h3>
            {decisionMakers.length
              ? <ul>{decisionMakers.map((s) => <li key={s.id}><Link href={`/dashboard/crm/contact/${s.contact_id}`}>{s.name}</Link>{s.job_title ? `, ${s.job_title}` : ''} <span className={`badge ${ATTITUDE_BADGE[s.attitude]}`}>{ATTITUDES[s.attitude]}</span></li>)}</ul>
              : <p className="muted">No decision maker mapped. Add one on the Stakeholders tab.</p>}
          </section>
        </div>
      )}

      {tab === 'objectives' && (
        <div className="card table-wrap">
          <div className="page-head"><h2>Our objectives</h2>{can && <button onClick={() => setForm({ kind: 'objective' })}>Add an objective</button>}</div>
          <p className="muted small">The revenue target is on the plan itself and its actual comes from invoices. Add other measurable goals here.</p>
          <table>
            <thead><tr><th>Objective</th><th className="num">Target</th><th className="num">Actual</th><th>Due</th><th>Status</th>{can && <th />}</tr></thead>
            <tbody>
              <tr>
                <td><strong>Revenue</strong></td><td className="num">{rev.target ? money(rev.target) : '—'}</td><td className="num">{money(rev.actual)}</td>
                <td>{formatDate(plan.period_end)}</td><td>{rev.target ? `${pct(Number(rev.actual), Number(rev.target))}%` : '—'}</td>{can && <td />}
              </tr>
              {rev.share_target && (
                <tr><td><strong>Share of wallet</strong></td><td className="num">{rev.share_target}%</td><td className="num">{rev.share ?? '—'}{rev.share !== null ? '%' : ''}</td><td>{formatDate(plan.period_end)}</td><td>—</td>{can && <td />}</tr>
              )}
              {data.objectives.map((o: any) => (
                <tr key={o.id}>
                  <td className="wrap">{o.title}{o.measure && <div className="muted small">{o.measure}</div>}</td>
                  <td className="num">{o.target ?? '—'}{o.unit && o.target !== null ? ` ${o.unit}` : ''}</td>
                  <td className="num">{o.actual ?? '—'}{o.unit && o.actual !== null ? ` ${o.unit}` : ''}</td>
                  <td>{formatDate(o.due_on)}</td>
                  <td><span className={`badge ${OBJ_BADGE[o.status]}`}>{OBJ_STATUS[o.status]}</span></td>
                  {can && <td className="num">
                    <button className="ghost small" onClick={() => setForm({ kind: 'objective', item: o })}>Edit</button>
                    <button className="ghost small" onClick={() => remove('objective', o.id, 'this objective')}>Remove</button>
                  </td>}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {tab === 'stakeholders' && (
        <div className="card stack">
          <div className="page-head">
            <h2>Stakeholder map</h2>
            {can && <div className="row-actions">
              <button onClick={() => setForm({ kind: 'contact' })}>New contact</button>
              <button onClick={() => setForm({ kind: 'stakeholder' })}>Add a person</button>
            </div>}
          </div>
          {stakeholders.length === 0
            ? <EmptyState compact icon="contact" title="Nobody mapped yet" line="Add the decision makers, champions and blockers, and who on our side owns each relationship."
              action={can ? { label: 'Add a person', onClick: () => setForm({ kind: 'stakeholder' }) } : undefined} />
            : (
              <div className={styles.map}>
                {stakeholders.map((s) => (
                  <div key={s.id} className={`${styles.person} ${styles[s.attitude]}`}>
                    <div className={styles.personHead}>
                      <Link href={`/dashboard/crm/contact/${s.contact_id}`}><strong>{s.name}</strong></Link>
                      <Strength value={s.strength} />
                    </div>
                    {s.job_title && <span className="muted small">{s.job_title}</span>}
                    <span>{ROLES[s.role]} · <span className={`badge ${ATTITUDE_BADGE[s.attitude]}`}>{ATTITUDES[s.attitude]}</span></span>
                    <span className="small">Our owner: {s.our_owner || 'nobody yet'}</span>
                    {s.notes && <span className="small wrap">{s.notes}</span>}
                    {can && <div className="row-actions">
                      <button className="ghost small" onClick={() => setForm({ kind: 'stakeholder', item: s })}>Edit</button>
                      <button className="ghost small" onClick={() => remove('stakeholder', s.id, s.name, ' The contact stays in CRM.')}>Remove</button>
                    </div>}
                  </div>
                ))}
              </div>
            )}
        </div>
      )}

      {tab === 'opportunities' && (
        <div className="stack">
          <div className="card table-wrap">
            <div className="page-head"><h2>Whitespace and opportunities</h2>{can && <div className="row-actions">
              <button onClick={() => setForm({ kind: 'opportunity' })}>Add an idea</button>
              <button className="primary" onClick={() => setForm({ kind: 'deal' })}>New deal</button>
            </div>}</div>
            <table>
              <thead><tr><th>Opportunity</th><th>Product</th><th className="num">Value</th><th>Expected</th><th>Where it stands</th>{can && <th />}</tr></thead>
              <tbody>
                {data.opportunities.length === 0 && <tr><td colSpan={can ? 6 : 5}><EmptyState compact icon="deal" title="No opportunities yet" line="Note where you could sell more, then turn each idea into a deal when it is real." /></td></tr>}
                {data.opportunities.map((o: any) => (
                  <tr key={o.id}>
                    <td className="wrap">{o.deal_id ? <Link href={`/dashboard/crm/deal/${o.deal_id}`}>{o.deal_title || o.title}</Link> : o.title}{o.notes && <div className="muted small">{o.notes}</div>}</td>
                    <td>{o.product || '—'}</td>
                    <td className="num">{o.deal_id ? money(o.deal_value) : o.estimated_value !== null ? money(o.estimated_value) : '—'}</td>
                    <td>{formatDate(o.expected_on)}</td>
                    <td><span className={`badge ${OPP_BADGE[o.state]}`}>{OPP_STATE[o.state]}</span>{o.deal_stage && o.state === 'open' && <div className="muted small">{o.deal_stage}</div>}</td>
                    {can && <td className="num">
                      {!o.deal_id && !o.dropped && <button className="ghost small" onClick={() => setForm({ kind: 'deal', item: o })}>Make a deal</button>}
                      <button className="ghost small" onClick={() => setForm({ kind: 'opportunity', item: o })}>Edit</button>
                      <button className="ghost small" onClick={() => remove('opportunity', o.id, 'this opportunity', o.deal_id ? ' The deal stays in the pipeline.' : '')}>Remove</button>
                    </td>}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <div className="card table-wrap">
            <h2>All deals with {data.company.name}</h2>
            <p className="muted small">Live from the pipeline. Add a deal to the plan to track it as an opportunity.</p>
            <table>
              <thead><tr><th>Deal</th><th>Stage</th><th className="num">Value</th><th>Expected close</th>{can && <th />}</tr></thead>
              <tbody>
                {data.deals.length === 0 && <tr><td colSpan={can ? 5 : 4} className="muted">No deals with this company yet.</td></tr>}
                {data.deals.map((d: any) => (
                  <tr key={d.id}>
                    <td className="wrap"><Link href={`/dashboard/crm/deal/${d.id}`}>{d.title}</Link></td>
                    <td><span className={`badge ${d.kind}`}>{d.stage}</span></td>
                    <td className="num">{money(d.value)}</td>
                    <td>{formatDate(d.expected_close)}</td>
                    {can && <td className="num">{d.in_plan ? <span className="muted small">In the plan</span> : <button className="ghost small" onClick={() => addDealToPlan(d)}>Add to plan</button>}</td>}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}

      {tab === 'risks' && (
        <div className="card table-wrap">
          <div className="page-head"><h2>Risks to the account</h2>{can && <button onClick={() => setForm({ kind: 'risk' })}>Add a risk</button>}</div>
          <table>
            <thead><tr><th>Risk</th><th>Likelihood</th><th>Impact</th><th>What we are doing</th><th>Owner</th><th>Status</th>{can && <th />}</tr></thead>
            <tbody>
              {data.risks.length === 0 && <tr><td colSpan={can ? 7 : 6} className="muted">No risks noted. Think about competitors, budget cuts, a champion leaving or service problems.</td></tr>}
              {data.risks.map((r: any) => (
                <tr key={r.id}>
                  <td className="wrap">{r.title}</td>
                  <td>{LEVELS[r.likelihood]}</td>
                  <td><span className={`badge ${r.impact === 'high' ? 'overdue' : r.impact === 'medium' ? 'waiting' : ''}`}>{LEVELS[r.impact]}</span></td>
                  <td className="wrap">{r.mitigation || '—'}</td>
                  <td className="wrap">{r.owner || '—'}</td>
                  <td>{r.status === 'open' ? 'Open' : 'Closed'}</td>
                  {can && <td className="num">
                    <button className="ghost small" onClick={() => setForm({ kind: 'risk', item: r })}>Edit</button>
                    <button className="ghost small" onClick={() => remove('risk', r.id, 'this risk')}>Remove</button>
                  </td>}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {tab === 'actions' && (
        <div className="card table-wrap">
          <div className="page-head"><h2>Action plan</h2>{can && <button onClick={() => setForm({ kind: 'task' })}>Add a task</button>}</div>
          <p className="muted small">Each action is a CRM task, so it also shows in <Link href="/dashboard/crm/tasks">Activities</Link> and on the company timeline.</p>
          <table>
            <thead><tr><th>Done</th><th>Task</th><th>Due</th><th>Owner</th>{can && <th />}</tr></thead>
            <tbody>
              {data.actions.length === 0 && <tr><td colSpan={can ? 5 : 4} className="muted">No actions yet. Add the next few things that move this account forward.</td></tr>}
              {data.actions.map((a: any) => {
                const late = !a.done_at && a.due_on && a.due_on < today();
                return (
                  <tr key={a.id}>
                    <td><input type="checkbox" aria-label={`Mark ${a.subject} ${a.done_at ? 'not done' : 'done'}`} checked={Boolean(a.done_at)} disabled={!can} onChange={() => toggleTask(a)} /></td>
                    <td className="wrap" style={a.done_at ? { textDecoration: 'line-through' } : undefined}>{a.subject}</td>
                    <td>{formatDate(a.due_on)}{late && <> <span className="badge overdue">Late</span></>}</td>
                    <td className="wrap">{a.owner || '—'}</td>
                    {can && <td className="num"><button className="ghost small" onClick={() => remove('action', a.id, 'this task', ' The task stays in Activities.')}>Unlink</button></td>}
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      {tab === 'reviews' && (
        <div className="card stack">
          <div className="page-head"><h2>Quarterly reviews</h2>{can && <button className="primary" onClick={() => setForm({ kind: 'review' })}>Record a review</button>}</div>
          <p className="muted small">Next review: {plan.next_review_on ? formatDate(plan.next_review_on) : 'not set'}. The owner gets a reminder in the bell a week before, and again if it is late.</p>
          {data.reviews.length === 0 && <p className="muted">No reviews recorded yet.</p>}
          {data.reviews.map((v: any) => (
            <div key={v.id} className="card">
              <div className="page-head">
                <div><strong>{formatDate(v.review_on)}</strong> <RagBadge rag={v.rag} /> <span className="muted small">by {v.reviewed_by_name || 'someone'} · revenue to date {money(v.revenue_at_review)}</span></div>
                {can && <button className="ghost small" onClick={() => remove('review', v.id, 'this review', ' The plan keeps its current RAG and next review date.')}>Remove</button>}
              </div>
              {v.notes && <p className={styles.prose}>{v.notes}</p>}
              {v.next_steps && <p className={styles.prose}><strong>Next steps:</strong> {v.next_steps}</p>}
              {v.next_review_on && <p className="muted small">Next review set for {formatDate(v.next_review_on)}</p>}
            </div>
          ))}
        </div>
      )}

      {tab === 'summary' && <Summary data={data} />}

      {form?.kind === 'plan' && lists && (
        <PlanForm plan={plan} companies={lists.companies} people={people} onClose={() => setForm(null)}
          onSaved={async () => { toast.success('Plan saved'); await load(); }} />
      )}
      {form?.kind === 'objective' && (
        <FieldsModal title={form.item ? 'Edit objective' : 'Add an objective'} onClose={() => setForm(null)}
          initial={form.item || { title: '', measure: '', target: '', actual: '', unit: '', due_on: plan.period_end, status: 'on_track' }}
          fields={[
            { key: 'title', label: 'Objective', required: true, placeholder: 'For example: Roll out payroll to all branches' },
            { key: 'measure', label: 'How we measure it', placeholder: 'For example: Employees on payroll' },
            { key: 'target', label: 'Target', type: 'number', step: 'any' },
            { key: 'actual', label: 'Actual so far', type: 'number', step: 'any' },
            { key: 'unit', label: 'Unit', placeholder: 'seats, sites, %' },
            { key: 'due_on', label: 'By', type: 'date' },
            { key: 'status', label: 'Status', type: 'select', options: Object.entries(OBJ_STATUS) }
          ]}
          onSave={(v) => saveItem('objective', form.item, v)} />
      )}
      {form?.kind === 'stakeholder' && (
        <FieldsModal title={form.item ? `Edit ${form.item.name}` : 'Add a person to the map'} onClose={() => setForm(null)}
          initial={form.item || { contact_id: '', role: 'influencer', attitude: 'neutral', strength: '3', our_owner_id: '', notes: '' }}
          fields={[
            { key: 'contact_id', label: 'Contact', type: 'select', required: true, options: [['', 'Choose a contact'],
              ...data.contacts.filter((c: any) => c.id === form.item?.contact_id || !stakeholders.some((s) => s.contact_id === c.id))
                .map((c: any): [string, string] => [c.id, `${c.name}${c.job_title ? `, ${c.job_title}` : ''}${c.in_company ? '' : ' (other company)'}`])] },
            { key: 'role', label: 'Role in the decision', type: 'select', options: Object.entries(ROLES) },
            { key: 'attitude', label: 'Attitude to us', type: 'select', options: Object.entries(ATTITUDES) },
            { key: 'strength', label: 'Relationship strength', type: 'select', options: [['1', '1 (barely know them)'], ['2', '2'], ['3', '3'], ['4', '4'], ['5', '5 (very strong)']] },
            { key: 'our_owner_id', label: 'Our relationship owner', type: 'select', options: peopleOptions(people) },
            { key: 'notes', label: 'Notes', type: 'textarea', wide: true, placeholder: 'What they care about, how best to work with them' }
          ]}
          onSave={(v) => saveItem('stakeholder', form.item, { ...v, strength: String(v.strength) })} />
      )}
      {form?.kind === 'contact' && (
        <ContactForm initial={{ company_id: data.company.id }} onClose={() => setForm((f) => (f?.kind === 'contact' ? null : f))}
          onSaved={async (result: any) => { toast.success('Contact added'); await load(); if (result?.id) setForm({ kind: 'stakeholder', item: undefined }); }} />
      )}
      {form?.kind === 'opportunity' && (
        <FieldsModal title={form.item ? 'Edit opportunity' : 'Add an idea'} onClose={() => setForm(null)}
          initial={form.item || { title: '', product: plan.cross_sell?.[0] || '', estimated_value: '', expected_on: '', notes: '', dropped: false }}
          fields={[
            { key: 'title', label: 'Opportunity', required: !form.item?.deal_id, placeholder: 'For example: Inventory for the new warehouse' },
            { key: 'product', label: 'Product', placeholder: 'What we would sell' },
            { key: 'estimated_value', label: 'Estimated value', type: 'number', min: 0, step: '0.01' },
            { key: 'expected_on', label: 'Expected by', type: 'date' },
            { key: 'dropped', label: 'Dropped (no longer worth chasing)', type: 'checkbox' },
            { key: 'notes', label: 'Notes', type: 'textarea', wide: true }
          ]}
          onSave={(v) => saveItem('opportunity', form.item, { ...v, deal_id: form.item?.deal_id || '' })} />
      )}
      {form?.kind === 'deal' && (
        <DealForm
          initial={{ company_id: data.company.id, title: form.item?.title || '', value: form.item?.estimated_value ?? '', expected_close: form.item?.expected_on || '' }}
          onClose={() => setForm(null)}
          onSaved={async (deal: any) => {
            if (deal?.id) {
              const o = form.item;
              await rpc('crm', 'save_account_plan_item', {
                p_plan: id, p_kind: 'opportunity', p_id: o?.id || null,
                p_data: { title: o?.title || deal.title, product: o?.product || '', estimated_value: o?.estimated_value ?? '', expected_on: o?.expected_on || '', notes: o?.notes || '', deal_id: deal.id }
              });
            }
            toast.success('Deal created', { detail: 'It is in the pipeline and linked to this plan' });
            await load();
          }} />
      )}
      {form?.kind === 'risk' && (
        <FieldsModal title={form.item ? 'Edit risk' : 'Add a risk'} onClose={() => setForm(null)}
          initial={form.item || { title: '', likelihood: 'medium', impact: 'medium', mitigation: '', owner_id: plan.owner_id || '', status: 'open' }}
          fields={[
            { key: 'title', label: 'Risk', required: true, placeholder: 'For example: Their new CFO wants to re-tender' },
            { key: 'likelihood', label: 'Likelihood', type: 'select', options: Object.entries(LEVELS) },
            { key: 'impact', label: 'Impact', type: 'select', options: Object.entries(LEVELS) },
            { key: 'owner_id', label: 'Owner', type: 'select', options: peopleOptions(people) },
            { key: 'status', label: 'Status', type: 'select', options: [['open', 'Open'], ['closed', 'Closed']] },
            { key: 'mitigation', label: 'What we are doing about it', type: 'textarea', wide: true }
          ]}
          onSave={(v) => saveItem('risk', form.item, v)} />
      )}
      {form?.kind === 'task' && (
        <FieldsModal title="Add a task to the action plan" onClose={() => setForm(null)} saveLabel="Add task"
          initial={{ subject: '', due_on: today(), owner_id: plan.owner_id || '', contact_id: '', deal_id: '', body: '' }}
          fields={[
            { key: 'subject', label: 'Task', required: true, placeholder: 'For example: Book a lunch with their CFO' },
            { key: 'due_on', label: 'Due', type: 'date', required: true },
            { key: 'owner_id', label: 'Owner', type: 'select', options: peopleOptions(people, 'Me') },
            { key: 'contact_id', label: 'With', type: 'select', options: [['', 'Nobody in particular'], ...stakeholders.map((s): [string, string] => [s.contact_id, s.name])] },
            { key: 'deal_id', label: 'For deal', type: 'select', options: [['', 'No deal'], ...data.deals.filter((d: any) => d.kind === 'open').map((d: any): [string, string] => [d.id, d.title])] },
            { key: 'body', label: 'Details (optional)', type: 'textarea', wide: true }
          ]}
          onSave={async (v) => {
            // The usual CRM task endpoint, so the task shows in Activities too
            const task = await api.post('/api/crm/activities', {
              kind: 'task', subject: v.subject, due_on: v.due_on, body: v.body || undefined, company_id: data.company.id,
              owner_id: v.owner_id || undefined, contact_id: v.contact_id || undefined, deal_id: v.deal_id || undefined
            });
            await rpc('crm', 'link_account_plan_action', { p_plan: id, p_activity: task.id });
            toast.success('Task added', { detail: 'Also in Activities' });
            await load();
          }} />
      )}
      {form?.kind === 'review' && (
        <FieldsModal title="Record a quarterly review" onClose={() => setForm(null)} saveLabel="Save review"
          initial={{ review_on: today(), rag: plan.rag || 'green', notes: '', next_steps: '', next_review_on: '' }}
          fields={[
            { key: 'review_on', label: 'Review date', type: 'date', required: true },
            { key: 'rag', label: 'How the account is going', type: 'select', options: Object.entries(RAG) },
            { key: 'next_review_on', label: 'Next review', type: 'date', hint: `Left blank: ${plan.review_every_months} months after this one` },
            { key: 'notes', label: 'What we discussed', type: 'textarea', wide: true, placeholder: 'Progress against targets, what changed at the customer' },
            { key: 'next_steps', label: 'Next steps', type: 'textarea', wide: true, placeholder: 'Add these as tasks on the Action plan tab too' }
          ]}
          onSave={async (v) => {
            await rpc('crm', 'add_account_plan_review', { p_plan: id, p_data: v });
            toast.success('Review saved', { detail: 'RAG and next review date updated' });
            await load();
          }}>
          <p className="muted small">Revenue to date ({money(rev.actual)}) is saved with the review so you can compare quarters later.</p>
        </FieldsModal>
      )}
    </div>
  );
}

// ------------------------------------------------------------ one-page summary
function Summary({ data }: { data: any }) {
  const { plan, revenue: rev, company } = data;
  const lastReview = data.reviews[0];
  const openOpps = data.opportunities.filter((o: any) => o.state === 'idea' || o.state === 'open');
  const openActions = data.actions.filter((a: any) => !a.done_at).slice(0, 8);
  const p = pct(Number(rev.actual), num(rev.target));
  const printedOn = useMemo(() => new Date().toLocaleDateString(), []);
  return (
    <div className="stack">
      <div className="row-actions no-print">
        <span className="muted small grow">One page for a meeting or the account team. Use Print to save it as a PDF.</span>
        <button className="primary" onClick={() => window.print()}>Print or save as PDF</button>
      </div>
      <article className={`card ${styles.sheet}`}>
        <header className={styles.sheetHead}>
          <div>
            <h1>{company.name}</h1>
            <div>{plan.title} · {TIERS[plan.tier]} account · {formatDate(plan.period_start)} to {formatDate(plan.period_end)}</div>
            <div className="muted small">Owner: {plan.owner || '—'} · Printed {printedOn}</div>
          </div>
          <div>
            <div>Status: <RagBadge rag={plan.rag} /></div>
            <div className="small">Last review: {lastReview ? formatDate(lastReview.review_on) : 'none yet'}</div>
            <div className="small">Next review: {formatDate(plan.next_review_on)}</div>
          </div>
        </header>

        <section className={styles.figures}>
          <div><span className="muted small">Revenue</span><strong>{money(rev.actual)}</strong></div>
          <div><span className="muted small">Target</span><strong>{rev.target ? money(rev.target) : '—'}</strong></div>
          <div><span className="muted small">Of target</span><strong>{p !== null ? `${p}%` : '—'}</strong></div>
          <div><span className="muted small">Share of wallet</span><strong>{rev.share !== null && rev.share !== undefined ? `${rev.share}%` : '—'}{rev.share_target ? ` / ${rev.share_target}%` : ''}</strong></div>
          <div><span className="muted small">Last year</span><strong>{money(rev.last_year)}</strong></div>
        </section>

        <div className={styles.sheetGrid}>
          <section>
            <h2>Relationship</h2>
            <p className={styles.prose}>{plan.relationship_summary || '—'}</p>
          </section>
          <section>
            <h2>Their goals</h2>
            <p className={styles.prose}>{plan.business_goals || '—'}</p>
          </section>
          <section>
            <h2>Our objectives</h2>
            <ul>
              {rev.target && <li>Revenue {money(rev.target)} ({p}% so far)</li>}
              {data.objectives.map((o: any) => <li key={o.id}>{o.title}{o.target !== null ? `: ${o.actual ?? 0} of ${o.target}${o.unit ? ` ${o.unit}` : ''}` : ''} ({OBJ_STATUS[o.status]})</li>)}
              {plan.cross_sell?.length > 0 && <li>Cross-sell: {plan.cross_sell.join(', ')}</li>}
              {!rev.target && data.objectives.length === 0 && <li>None set</li>}
            </ul>
          </section>
          <section>
            <h2>Key people</h2>
            <table>
              <tbody>
                {data.stakeholders.slice(0, 8).map((s: any) => (
                  <tr key={s.id}><td>{s.name}</td><td>{ROLES[s.role]}</td><td>{ATTITUDES[s.attitude]}</td><td>{s.strength}/5</td><td>{s.our_owner || '—'}</td></tr>
                ))}
                {data.stakeholders.length === 0 && <tr><td>None mapped</td></tr>}
              </tbody>
            </table>
          </section>
          <section>
            <h2>Opportunities</h2>
            <ul>
              {openOpps.slice(0, 6).map((o: any) => <li key={o.id}>{o.deal_title || o.title}: {money(o.deal_id ? o.deal_value : o.estimated_value)} ({OPP_STATE[o.state]})</li>)}
              {openOpps.length === 0 && <li>None open</li>}
            </ul>
          </section>
          <section>
            <h2>Risks</h2>
            <ul>
              {data.risks.filter((r: any) => r.status === 'open').slice(0, 5).map((r: any) => <li key={r.id}>{r.title} ({LEVELS[r.impact]} impact){r.mitigation ? `: ${r.mitigation}` : ''}</li>)}
              {data.risks.filter((r: any) => r.status === 'open').length === 0 && <li>No open risks</li>}
            </ul>
          </section>
          <section>
            <h2>Next actions</h2>
            <ul>
              {openActions.map((a: any) => <li key={a.id}>{a.subject} · {formatDate(a.due_on)}{a.owner ? ` · ${a.owner}` : ''}</li>)}
              {openActions.length === 0 && <li>None open</li>}
            </ul>
          </section>
          <section>
            <h2>Last review</h2>
            {lastReview ? (
              <>
                <p className={styles.prose}>{lastReview.notes || '—'}</p>
                {lastReview.next_steps && <p className={styles.prose}><strong>Next steps:</strong> {lastReview.next_steps}</p>}
              </>
            ) : <p>No review yet</p>}
          </section>
        </div>
      </article>
    </div>
  );
}
