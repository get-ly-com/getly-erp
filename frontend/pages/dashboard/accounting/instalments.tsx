import Link from 'next/link';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { FilterPills, PageHead, StatusPill } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import k from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Instalment plans for property developers: each buyer pays a unit off in milestones
// (booking, foundation, structure, possession...). Milestones fall due on a date or when a
// construction stage is marked reached, and become ordinary invoices. Tables: migration 175.

export default function Instalments() {
  return <AppShell><InstalmentsApp /></AppShell>;
}

type Milestone = { id: string; position: number; name: string; amount: number; trigger: 'date' | 'stage'; due_date: string | null;
  reached_on: string | null; invoice_id: string | null; invoice_number: string | null; paid: number;
  state: 'paid' | 'overdue' | 'invoiced' | 'waiting' | 'due' | 'scheduled' };
type Plan = { id: string; unit: string; project: string; project_id: string; unit_status: string; buyer: string; buyer_email: string;
  buyer_phone: string; price: number; booked_on: string; due_days: number; sold_at_percent: number; status: string; note: string | null;
  paid: number; milestones: Milestone[] };
type Unit = { id: string; name: string; project: string; sale_price: number | null; status: string; buyer_id: string | null };
type Template = { id: string; name: string; milestones: Row[] };
type Data = { plans: Plan[]; units: Unit[]; contacts: { id: string; name: string }[]; projects: { id: string; name: string }[]; templates: Template[] };
type Row = { name: string; percent: string; trigger: 'date' | 'stage'; months_after: string };

// A common construction-linked plan, used until the company saves its own templates
const STANDARD: Row[] = [
  { name: 'Booking', percent: '10', trigger: 'date', months_after: '0' },
  { name: 'Agreement', percent: '10', trigger: 'date', months_after: '1' },
  { name: 'Foundation', percent: '20', trigger: 'stage', months_after: '' },
  { name: 'Structure', percent: '20', trigger: 'stage', months_after: '' },
  { name: 'Finishing', percent: '20', trigger: 'stage', months_after: '' },
  { name: 'Possession', percent: '20', trigger: 'stage', months_after: '' }
];

const STATE_LABEL: Record<string, string> = { paid: 'Paid', overdue: 'Overdue', invoiced: 'Invoiced', waiting: 'Waiting for stage', due: 'Due', scheduled: 'Scheduled' };
const STATE_CLASS: Record<string, string> = { invoiced: 'sent', waiting: 'pending' };

type Form = { unit_id: string; buyer_id: string; price: string; booked_on: string; due_days: string; sold_at_percent: string; note: string; rows: Row[] };

function InstalmentsApp() {
  const canEdit = !!useAccount()?.canEdit;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<Form | null>(null);
  const [open, setOpen] = useState<string | null>(null);
  const [stage, setStage] = useState<{ project: string; name: string; on: string } | null>(null);
  const [show, setShow] = useState<'active' | 'all'>('active');
  const [q, setQ] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc<Data>('accounting', 'sale_plans_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const act = (fn: () => Promise<void>) => run(async () => {
    try {
      await fn();
      setError('');
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const needle = q.trim().toLowerCase();
  const plans = useMemo(() => (data?.plans || []).filter((p) => show === 'all' || p.status === 'active')
    .filter((p) => !needle || [p.buyer, p.unit, p.project, p.buyer_email].some((v) => String(v || '').toLowerCase().includes(needle))), [data, show, needle]);
  const live = (data?.plans || []).filter((p) => p.status === 'active');
  const all = live.flatMap((p) => p.milestones);
  const overdue = all.filter((m) => m.state === 'overdue');
  const soon = new Date(Date.now() + 30 * 86400000).toISOString().slice(0, 10);
  const dueSoon = all.filter((m) => ['due', 'invoiced', 'scheduled'].includes(m.state) && m.due_date && m.due_date <= soon);
  const outstanding = live.reduce((s, p) => s + Number(p.price) - Number(p.paid), 0);
  const collected = (data?.plans || []).filter((p) => p.status !== 'cancelled').reduce((s, p) => s + Number(p.paid), 0);
  const readyToInvoice = all.filter((m) => m.state === 'due').length;

  // Stage names that are still waiting in each project, for "Mark a stage reached"
  const waitingStages = useMemo(() => {
    const map = new Map<string, Set<string>>();
    live.forEach((p) => p.milestones.filter((m) => m.state === 'waiting').forEach((m) => {
      if (!map.has(p.project_id)) map.set(p.project_id, new Set());
      map.get(p.project_id)!.add(m.name);
    }));
    return map;
  }, [data]);

  const newForm = (): Form => ({ unit_id: '', buyer_id: '', price: '', booked_on: today(), due_days: '14', sold_at_percent: '100', note: '',
    rows: (data?.templates[0]?.milestones || STANDARD).map((r) => ({ ...r, percent: String(r.percent), months_after: String(r.months_after ?? '') })) });

  const percentTotal = form ? form.rows.reduce((s, r) => s + (Number(r.percent) || 0), 0) : 0;
  const formPrice = form ? Number(form.price) || 0 : 0;

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return act(async () => {
      await rpc('accounting', 'create_sale_plan', { p_data: {
        unit_id: form.unit_id, buyer_id: form.buyer_id, price: form.price, booked_on: form.booked_on, due_days: form.due_days,
        sold_at_percent: form.sold_at_percent, note: form.note,
        milestones: form.rows.map((r) => ({ name: r.name, percent: r.percent, trigger: r.trigger, months_after: r.trigger === 'date' ? r.months_after : null }))
      } });
      toast.success('Plan started', { detail: 'The unit is reserved for the buyer. Anything due today has been invoiced.' });
      setForm(null);
    });
  };

  const saveTemplate = () => {
    if (!form) return;
    const name = window.prompt('Name this plan template (e.g. Tower B standard)');
    if (!name) return;
    return act(async () => {
      await rpc('accounting', 'save_sale_plan_template', { p_id: null, p_name: name,
        p_milestones: form.rows.map((r) => ({ name: r.name, percent: Number(r.percent), trigger: r.trigger, months_after: r.months_after === '' ? null : Number(r.months_after) })) });
      toast.success('Template saved');
    });
  };

  const reach = (event: FormEvent) => {
    event.preventDefault();
    if (!stage) return;
    return act(async () => {
      const res = await rpc<{ invoiced: number }>('accounting', 'reach_project_stage', { p_project: stage.project, p_stage: stage.name, p_on: stage.on });
      toast.success(`${stage.name} reached`, { detail: `${res.invoiced} buyer ${res.invoiced === 1 ? 'invoice' : 'invoices'} raised` });
      setStage(null);
    });
  };

  const runDue = () => act(async () => {
    const n = await rpc<number>('accounting', 'run_sale_invoices');
    toast.success(n ? `${n} ${n === 1 ? 'invoice' : 'invoices'} raised` : 'Nothing is due yet');
  });

  const invoiceOne = (m: Milestone) => act(async () => {
    await rpc('accounting', 'invoice_sale_milestone', { p_milestone: m.id });
    toast.success(`${m.name} invoiced`);
  });

  const reachOne = async (m: Milestone) => {
    if (!(await confirmDialog(`Mark "${m.name}" reached today and invoice this buyer?`))) return;
    return act(async () => {
      await rpc('accounting', 'reach_sale_stage', { p_milestone: m.id, p_on: today(), p_invoice: true });
      toast.success(`${m.name} invoiced`);
    });
  };

  const cancel = (p: Plan) => {
    const reason = window.prompt(`Cancel the plan for ${p.buyer} on unit ${p.unit}? Give a reason (optional).`);
    if (reason === null) return;
    return act(async () => {
      const res = await rpc<{ paid: number; unit_freed: boolean }>('accounting', 'cancel_sale_plan', { p_plan: p.id, p_reason: reason });
      toast.success('Plan cancelled', { detail: res.unit_freed ? 'The unit is available again.'
        : `The buyer has paid ${money(res.paid)}, so the unit stays reserved until you settle the refund and free it on the unit board.` });
    });
  };

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Instalment plans didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={4} columns={6} />}</div>;

  const unit = data.units.find((u) => u.id === form?.unit_id);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Instalment plans" line="Each buyer pays their unit off in milestones such as booking, foundation and possession. Milestones fall due on a date or when you mark a construction stage reached, and are invoiced automatically.">
        {canEdit && <>
          <button onClick={() => setStage({ project: data.projects[0]?.id || '', name: '', on: today() })} disabled={!live.length}>Mark a stage reached</button>
          <button onClick={runDue} disabled={busy || !readyToInvoice}>Raise due invoices{readyToInvoice ? ` (${readyToInvoice})` : ''}</button>
          <button className="primary" onClick={() => setForm(newForm())} disabled={!data.units.length}>New plan</button>
        </>}
      </PageHead>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {(overdue.length > 0 || readyToInvoice > 0) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {overdue.length > 0 && <li><b>{overdue.length}</b> {overdue.length === 1 ? 'instalment is' : 'instalments are'} overdue, {money(overdue.reduce((s, m) => s + Number(m.amount) - Number(m.paid), 0))} in all. Chase the buyers below.</li>}
            {readyToInvoice > 0 && <li><b>{readyToInvoice}</b> {readyToInvoice === 1 ? 'milestone is' : 'milestones are'} due but not invoiced yet. {canEdit && <button type="button" className="link" disabled={busy} onClick={runDue}>Raise due invoices</button>}</li>}
          </ul>
        </div>
      )}

      <div className="stats">
        <div className="card"><span className="stat-label">Due in the next 30 days</span><strong className="stat-value">{money(dueSoon.reduce((s, m) => s + Number(m.amount) - Number(m.paid), 0))}</strong><span className="muted small">{dueSoon.length} milestones</span></div>
        <div className="card"><span className="stat-label">Overdue</span><strong className={`stat-value ${overdue.length ? 'error' : ''}`}>{money(overdue.reduce((s, m) => s + Number(m.amount) - Number(m.paid), 0))}</strong><span className="muted small">{overdue.length} instalments</span></div>
        <div className="card"><span className="stat-label">Collected</span><strong className="stat-value">{money(collected)}</strong><span className="muted small">across all plans</span></div>
        <div className="card"><span className="stat-label">Still to collect</span><strong className="stat-value">{money(outstanding)}</strong><span className="muted small">{live.length} active plans</span></div>
      </div>

      {stage && (
        <form className="card" onSubmit={reach}>
          <h2>Mark a construction stage reached</h2>
          <p className="muted">Every buyer in the project with a milestone of this name is invoiced, due {data.plans[0]?.due_days ?? 14} days from the date you give.</p>
          <div className="form-grid">
            <label>Project<select required value={stage.project} onChange={(e) => setStage({ ...stage, project: e.target.value, name: '' })}>
              {data.projects.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select></label>
            <label>Stage<select required value={stage.name} onChange={(e) => setStage({ ...stage, name: e.target.value })}>
              <option value="">Choose…</option>
              {Array.from(waitingStages.get(stage.project) || []).map((n) => <option key={n} value={n}>{n}</option>)}
            </select></label>
            <label>Reached on<input type="date" required value={stage.on} max={today()} onChange={(e) => setStage({ ...stage, on: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setStage(null)}>Cancel</button><button className="primary" disabled={busy || !stage.name}>Mark reached and invoice</button></div>
        </form>
      )}

      {form && (
        <form className="card" onSubmit={save}>
          <h2>New instalment plan</h2>
          <div className="form-grid">
            <label>Unit<select required value={form.unit_id} onChange={(e) => {
              const u = data.units.find((x) => x.id === e.target.value);
              setForm({ ...form, unit_id: e.target.value, price: u?.sale_price ? String(u.sale_price) : form.price, buyer_id: u?.buyer_id || form.buyer_id });
            }}>
              <option value="">Choose a unit…</option>
              {data.units.map((u) => <option key={u.id} value={u.id}>{u.project} · {u.name}{u.status !== 'available' ? ` (${u.status})` : ''}</option>)}
            </select></label>
            <label>Buyer<select required value={form.buyer_id} onChange={(e) => setForm({ ...form, buyer_id: e.target.value })}>
              <option value="">Choose a contact…</option>
              {data.contacts.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select></label>
            <label>Sale price<input required type="number" min="0.01" step="0.01" value={form.price} onChange={(e) => setForm({ ...form, price: e.target.value })} /></label>
            <label>Booked on<input required type="date" value={form.booked_on} onChange={(e) => setForm({ ...form, booked_on: e.target.value })} /></label>
            <label>Days to pay after a stage<input required type="number" min="0" max="365" value={form.due_days} onChange={(e) => setForm({ ...form, due_days: e.target.value })} /></label>
            <label>Mark sold once paid (%)<input required type="number" min="1" max="100" value={form.sold_at_percent} onChange={(e) => setForm({ ...form, sold_at_percent: e.target.value })} /></label>
          </div>
          {unit && unit.status !== 'available' && <p className="muted small">This unit is already {unit.status}. Starting a plan keeps it with the same buyer.</p>}

          <div className="row" style={{ justifyContent: 'space-between', alignItems: 'center', marginTop: 16 }}>
            <h3 style={{ margin: 0 }}>Payment milestones</h3>
            {data.templates.length > 0 && (
              <select aria-label="Load a template" value="" onChange={(e) => {
                const t = data.templates.find((x) => x.id === e.target.value);
                if (t) setForm({ ...form, rows: t.milestones.map((r) => ({ ...r, percent: String(r.percent), months_after: String(r.months_after ?? '') })) });
              }}>
                <option value="">Load a template…</option>
                <option value="" disabled>──</option>
                {data.templates.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
              </select>
            )}
          </div>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Milestone</th><th className="num">%</th><th className="num">Amount</th><th>Falls due</th><th>Months after booking</th><th /></tr></thead>
              <tbody>
                {form.rows.map((r, i) => {
                  const set = (patch: Partial<Row>) => setForm({ ...form, rows: form.rows.map((x, j) => (j === i ? { ...x, ...patch } : x)) });
                  return (
                    <tr key={i}>
                      <td><input required aria-label="Milestone name" maxLength={120} value={r.name} onChange={(e) => set({ name: e.target.value })} /></td>
                      <td className="num"><input required aria-label="Percent of price" type="number" min="0.001" max="100" step="0.001" style={{ width: 90 }} value={r.percent} onChange={(e) => set({ percent: e.target.value })} /></td>
                      <td className="num">{money((formPrice * (Number(r.percent) || 0)) / 100)}</td>
                      <td><select aria-label="Falls due" value={r.trigger} onChange={(e) => set({ trigger: e.target.value as Row['trigger'] })}>
                        <option value="date">On a date</option><option value="stage">When the stage is reached</option>
                      </select></td>
                      <td>{r.trigger === 'date'
                        ? <input required aria-label="Months after booking" type="number" min="0" max="240" style={{ width: 80 }} value={r.months_after} onChange={(e) => set({ months_after: e.target.value })} />
                        : <span className="muted small">You mark it</span>}</td>
                      <td><button type="button" className="small" aria-label={`Remove ${r.name || 'milestone'}`} disabled={form.rows.length === 1}
                        onClick={() => setForm({ ...form, rows: form.rows.filter((_, j) => j !== i) })}>Remove</button></td>
                    </tr>
                  );
                })}
              </tbody>
              <tfoot><tr><td><button type="button" className="small" onClick={() => setForm({ ...form, rows: [...form.rows, { name: '', percent: '', trigger: 'stage', months_after: '' }] })}>Add milestone</button></td>
                <td className="num"><strong className={Math.abs(percentTotal - 100) > 0.01 ? 'error' : ''}>{Math.round(percentTotal * 1000) / 1000}%</strong></td>
                <td className="num"><strong>{money((formPrice * percentTotal) / 100)}</strong></td><td colSpan={3} /></tr></tfoot>
            </table>
          </div>
          <label>Note<textarea maxLength={1000} rows={2} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} placeholder="Payment terms agreed, discounts, parking bay…" /></label>
          <div className="form-actions">
            <button type="button" onClick={saveTemplate} disabled={busy || Math.abs(percentTotal - 100) > 0.01}>Save as template</button>
            <button type="button" onClick={() => setForm(null)}>Cancel</button>
            <button className="primary" disabled={busy || Math.abs(percentTotal - 100) > 0.01}>Start plan</button>
          </div>
        </form>
      )}

      {!data.units.length && !data.plans.length ? (
        <div className="card">
          <EmptyState icon="item" title="No units to sell yet" line="Add a project and its units on the unit board first. Then start a plan for each buyer here." />
        </div>
      ) : (
        <div className="card">
          <div className="row" style={{ justifyContent: 'space-between', marginBottom: 8 }}>
            <h2 style={{ margin: 0 }}>Buyers</h2>
            <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
            {data.plans.length > 8 && <label className={k.search}><span className="sr-only">Search plans</span>
              <input type="search" placeholder="Search buyer, unit or project" value={q} onChange={(e) => setQ(e.target.value)} /></label>}
            <FilterPills label="Show" value={show} onChange={(v) => setShow(v as 'active' | 'all')} options={[{ id: 'active', label: 'Active', count: live.length }, { id: 'all', label: 'All', count: data.plans.length }]} />
            </div>
          </div>
          {plans.length === 0 && needle ? <EmptyState compact icon="search" title="No plans match" line="Try another search." action={{ label: 'Clear filters', onClick: () => { setQ(''); setShow('all'); } }} /> : plans.length === 0 ? <EmptyState compact icon="money" title="No plans here" line={canEdit ? 'Start a plan for a buyer with New plan.' : 'Nothing to show.'} /> : (
            <div className="table-wrap">
              <table className={k.collapse}>
                <thead><tr><th>Buyer</th><th>Unit</th><th className={k.lo}>Plan</th><th className={`num ${k.lo}`}>Price</th><th className="num">Paid</th><th>Next</th></tr></thead>
                <tbody>
                  {plans.map((p) => {
                    const next = p.milestones.find((m) => m.state !== 'paid');
                    const pct = Math.round((Number(p.paid) / Number(p.price)) * 100);
                    const isOpen = open === p.id;
                    return [
                      <tr key={p.id} style={{ cursor: 'pointer' }} onClick={() => setOpen(isOpen ? null : p.id)} aria-expanded={isOpen}>
                        <td><button type="button" className="link" style={{ fontWeight: 600, padding: 0 }} onClick={(e) => { e.stopPropagation(); setOpen(isOpen ? null : p.id); }}>{p.buyer}</button></td>
                        <td>{p.project} · {p.unit} <StatusPill status={p.unit_status === 'sold' ? 'paid' : 'pending'} label={p.unit_status === 'sold' ? 'Sold' : p.unit_status === 'reserved' ? 'Reserved' : 'Available'} /></td>
                        <td className={k.lo}><StatusPill status={p.status} /></td>
                        <td className={`num ${k.lo}`}>{money(p.price)}</td>
                        <td className="num">{money(p.paid)} <span className="muted small">{pct}%</span></td>
                        <td>{next ? <>{next.name} <StatusPill status={STATE_CLASS[next.state] || next.state} label={STATE_LABEL[next.state]} />{next.due_date && <span className="muted small"> {formatDate(next.due_date)}</span>}</> : <span className="muted">Fully paid</span>}</td>
                      </tr>,
                      isOpen && (
                        <tr key={`${p.id}-x`}><td colSpan={6} style={{ background: 'var(--sunken)' }}>
                          <div className="row" style={{ justifyContent: 'space-between', flexWrap: 'wrap', gap: 8 }}>
                            <span className="muted small">Booked {formatDate(p.booked_on)} · pays within {p.due_days} days of a stage · sold at {Number(p.sold_at_percent)}% paid{p.buyer_email ? ` · ${p.buyer_email}` : ''}{p.buyer_phone ? ` · ${p.buyer_phone}` : ''}</span>
                            {canEdit && p.status === 'active' && <button className="small" onClick={() => cancel(p)} disabled={busy}>Cancel plan</button>}
                          </div>
                          <table style={{ marginTop: 8 }}>
                            <thead><tr><th>#</th><th>Milestone</th><th className="num">Amount</th><th className="num">Paid</th><th>Due</th><th>Status</th><th>Invoice</th></tr></thead>
                            <tbody>
                              {p.milestones.map((m) => (
                                <tr key={m.id}>
                                  <td>{m.position}</td>
                                  <td>{m.name}{m.trigger === 'stage' && <div className="muted small">{m.reached_on ? `Reached ${formatDate(m.reached_on)}` : 'Construction stage'}</div>}</td>
                                  <td className="num">{money(m.amount)}</td>
                                  <td className="num">{money(m.paid)}</td>
                                  <td>{m.due_date ? formatDate(m.due_date) : '—'}</td>
                                  <td><StatusPill status={STATE_CLASS[m.state] || m.state} label={STATE_LABEL[m.state]} /></td>
                                  <td>
                                    {m.invoice_id ? <Link href={`/dashboard/accounting/invoice/${m.invoice_id}`}>{m.invoice_number}</Link>
                                      : canEdit && p.status === 'active' && m.state === 'due' ? <button className="small" onClick={() => invoiceOne(m)} disabled={busy}>Invoice now</button>
                                      : canEdit && p.status === 'active' && m.state === 'waiting' ? <button className="small" onClick={() => reachOne(m)} disabled={busy}>Mark reached</button>
                                      : <span className="muted">—</span>}
                                  </td>
                                </tr>
                              ))}
                            </tbody>
                            <tfoot><tr><td /><td><strong>Balance</strong></td><td className="num"><strong>{money(p.price)}</strong></td><td className="num"><strong>{money(p.paid)}</strong></td>
                              <td colSpan={3}><strong>{money(Number(p.price) - Number(p.paid))}</strong> <span className="muted small">left to pay</span></td></tr></tfoot>
                          </table>
                          {p.note && <p className="muted small" style={{ whiteSpace: 'pre-wrap' }}>{p.note}</p>}
                        </td></tr>
                      )
                    ];
                  })}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}
    </div>
  );
}
