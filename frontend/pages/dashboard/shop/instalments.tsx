import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import shopCss from '@/styles/shop.module.css';
import Segmented from '@/components/ui/Segmented';
import ErrorNotice from '@/components/ErrorNotice';
import { CompareBars } from '@/components/ui/DataViz';
import ShopNav, { Attention, amount, cents } from '@/components/ShopNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { FREQ, TermsFields, defaultTerms } from '@/components/InstalmentTerms';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function ShopInstalments() {
  return <AppShell><InstalmentsApp /></AppShell>;
}

type View = 'overdue' | 'active' | 'completed';

// Next unpaid line and how late the plan is
const planState = (p: any, today: string) => {
  const unpaid = (p.lines || []).filter((l: any) => Number(l.paid) < Number(l.amount));
  const late = unpaid.filter((l: any) => l.due_date < today);
  return {
    next: unpaid[0] || null,
    overdue: cents(late.reduce((n: number, l: any) => n + Number(l.amount) - Number(l.paid), 0)),
    lateSince: late[0]?.due_date || null,
    owed: cents(Number(p.total) - Number(p.paid))
  };
};

function InstalmentsApp() {
  const account = useAccount();
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [view, setView] = useState<View>('overdue');
  const [open, setOpen] = useState<any>(null);
  const [fromInvoice, setFromInvoice] = useState(false);
  const load = useCallback(async () => {
    try { setData(await rpc('commerce', 'instalments_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const plans = useMemo(() => (data?.plans || []).map((p: any) => ({ ...p, state: planState(p, data.today) })), [data]);
  const cur = data?.currency;
  const head = (
    <div className="page-head">
      <div>
        <h1>Instalment plans</h1>
        <p className="muted">Sell now, get paid over time. Start a plan from the register (Sell on instalments) or put an open invoice on a plan. Each sale is one invoice in Receivables; every payment you take here is recorded against it.</p>
      </div>
      {data?.can_manage && data.open_invoices.length > 0 && <button type="button" onClick={() => setFromInvoice(true)}>Plan for an invoice</button>}
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Plans didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonStats count={3} /><SkeletonTable rows={5} columns={6} /></div>;

  const active = plans.filter((p: any) => p.status === 'active');
  const overdue = active.filter((p: any) => p.state.overdue > 0);
  const shown = view === 'overdue' ? overdue : view === 'active' ? active : plans.filter((p: any) => p.status === 'completed');
  const owed = cents(active.reduce((n: number, p: any) => n + p.state.owed, 0));
  const late = cents(overdue.reduce((n: number, p: any) => n + p.state.overdue, 0));

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <Attention clear="Every active plan is up to date." items={[
        overdue.length > 0 && { label: `${overdue.length} ${overdue.length === 1 ? 'customer is' : 'customers are'} behind, ${amount(late, cur)} overdue`, onClick: () => setView('overdue'), cta: 'Show', tone: 'danger' }
      ]} />
      {active.length > 0 && <CompareBars rows={[{ label: 'Collected on active plans', pct: (() => { const t = active.reduce((n: number, p: any) => n + Number(p.total || 0), 0); return t ? (100 * (t - owed)) / t : 0; })(), tone: 'good' }, { label: 'Overdue share of what is owed', pct: owed ? (100 * late) / owed : 0, tone: late > 0 ? 'danger' : 'neutral' }]} />}
      <div className="stats">
        <div className="card"><span className="muted small">Still to collect</span><strong>{amount(owed, cur)}</strong><span className="muted small">{active.length} active plan{active.length === 1 ? '' : 's'}</span></div>
        <div className="card"><span className="muted small">Overdue</span><strong className={late > 0 ? 'error' : ''}>{amount(late, cur)}</strong><span className="muted small">{overdue.length} customer{overdue.length === 1 ? '' : 's'} behind</span></div>
        <div className="card"><span className="muted small">Paid off</span><strong>{plans.filter((p: any) => p.status === 'completed').length}</strong><span className="muted small">plans</span></div>
      </div>
      <Segmented label="Plans" value={view} onChange={(v) => setView(v)}
        options={([['overdue', `Overdue (${overdue.length})`], ['active', `Active (${active.length})`], ['completed', 'Paid off']] as [View, string][]).map(([value, label]) => ({ value, label }))} />
      <section className="card">
        {shown.length === 0 ? (
          <EmptyState compact icon={view === 'overdue' ? 'paid' : 'inbox'} title={view === 'overdue' ? 'Nobody is behind' : 'No plans here'}
            line={plans.length === 0 ? 'At the register, add the items and the customer, then choose “Sell on instalments”.' : 'Plans move here as their state changes.'} />
        ) : (
          <div className={`table-wrap ${shopCss.hide2} ${shopCss.hide3} ${shopCss.hide4}`}><table>
            <thead><tr><th>Customer</th><th>Sale</th><th className="num">Total</th><th className="num">Paid</th><th className="num">Owed</th><th>Next payment</th><th>{view === 'overdue' ? 'Overdue' : 'Plan'}</th><th /></tr></thead>
            <tbody>{shown.map((p: any) => (
              <tr key={p.id}>
                <td>{p.customer}<div className="muted small">{p.phone || p.email || ''}</div></td>
                <td>{p.order_number ? `#${p.order_number} · ` : ''}{p.invoice_number}</td>
                <td className="num">{amount(p.total, cur)}</td><td className="num">{amount(p.paid, cur)}</td><td className="num">{amount(p.state.owed, cur)}</td>
                <td>{p.state.next ? `${amount(Number(p.state.next.amount) - Number(p.state.next.paid), cur)} on ${p.state.next.due_date}` : 'None'}</td>
                <td>{view === 'overdue' ? <span className="error">{amount(p.state.overdue, cur)} since {p.state.lateSince}</span> : `${p.count} × ${FREQ[p.frequency]?.toLowerCase()}`}</td>
                <td><button type="button" className="small" onClick={() => setOpen(p)}>{p.status === 'active' ? 'Take payment' : 'View'}</button></td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </section>
      {open && <PlanView plan={open} currency={cur} today={data.today} canEdit={!!account?.canEdit} onClose={() => setOpen(null)} onPaid={() => { setOpen(null); load(); }} />}
      {fromInvoice && <FromInvoice invoices={data.open_invoices} currency={cur} onClose={() => setFromInvoice(false)} onSaved={() => { setFromInvoice(false); load(); }} />}
    </div>
  );
}

function PlanView({ plan, currency, today, canEdit, onClose, onPaid }: { plan: any; currency: string; today: string; canEdit: boolean; onClose: () => void; onPaid: () => void }) {
  const st = planState(plan, today);
  const suggested = st.overdue > 0 ? st.overdue : st.next ? cents(Number(st.next.amount) - Number(st.next.paid)) : 0;
  const [form, setForm] = useState({ amount: suggested ? suggested.toFixed(2) : '', method: 'cash', reference: '' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    const value = Number(form.amount);
    if (!(await confirmDialog(`Record ${amount(value, currency)} ${form.method} from ${plan.customer} against ${plan.invoice_number}?`))) return undefined;
    return run(async () => {
      try {
        await rpc('commerce', 'instalment_receive', { p_plan: plan.id, p_amount: value, p_method: form.method, p_reference: form.reference || null });
        toast.success('Payment recorded', { detail: `${amount(value, currency)} against ${plan.invoice_number}` });
        onPaid();
      } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={`${plan.customer} · ${plan.invoice_number}`} onClose={onClose}>
      <p className="muted">{amount(plan.total, currency)} in total, {amount(plan.paid, currency)} paid, {amount(st.owed, currency)} owed. {plan.count} {FREQ[plan.frequency]?.toLowerCase()} instalments{Number(plan.down_payment) > 0 ? ` after ${amount(plan.down_payment, currency)} down` : ''}.</p>
      <div className="table-wrap"><table>
        <thead><tr><th>#</th><th>Due</th><th className="num">Amount</th><th className="num">Paid</th><th /></tr></thead>
        <tbody>{plan.lines.map((l: any) => {
          const done = Number(l.paid) >= Number(l.amount);
          return (
            <tr key={l.position}><td>{l.position === 0 ? 'Down' : l.position}</td><td>{l.due_date}</td><td className="num">{amount(l.amount, currency)}</td><td className="num">{amount(l.paid, currency)}</td>
              <td>{done ? <span className="badge paid">Paid</span> : l.due_date < today ? <span className="badge overdue">Overdue</span> : Number(l.paid) > 0 ? <span className="badge pending">Part paid</span> : null}</td></tr>
          );
        })}</tbody>
      </table></div>
      {plan.receipts.length > 0 && (
        <details><summary>Payments received ({plan.receipts.length})</summary>
          <ul>{plan.receipts.map((r: any, i: number) => <li key={i}>{new Date(r.at).toLocaleString()}: {amount(r.amount, currency)} {r.method}{r.reference ? `, ${r.reference}` : ''}{r.by ? `, by ${r.by}` : ''}</li>)}</ul>
        </details>
      )}
      {plan.status === 'active' && canEdit ? (
        <form onSubmit={submit}>
          <div className="form-grid">
            <label>Amount received ({currency})<input type="number" min="0.01" step="0.01" max={st.owed} required value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} /></label>
            <label>How
              <select value={form.method} onChange={(e) => setForm({ ...form, method: e.target.value })}><option value="cash">Cash</option><option value="card">Card</option><option value="bank">Bank transfer</option></select>
            </label>
            <label style={{ gridColumn: '1 / -1' }}>Reference<input maxLength={200} value={form.reference} onChange={(e) => setForm({ ...form, reference: e.target.value })} placeholder="Receipt or transfer number" /></label>
          </div>
          {problem && <p className="error">{problem}</p>}
          <div className="form-actions"><button className="primary" disabled={busy}>Record payment</button><button type="button" onClick={onClose}>Close</button></div>
        </form>
      ) : <div className="form-actions"><button type="button" className="primary always" onClick={onClose}>Close</button></div>}
    </Modal>
  );
}

function FromInvoice({ invoices, currency, onClose, onSaved }: { invoices: any[]; currency: string; onClose: () => void; onSaved: () => void }) {
  const [invoice, setInvoice] = useState<string>(invoices[0]?.id || '');
  const [form, setForm] = useState<any>({ ...defaultTerms(), down_method: 'bank' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const inv = invoices.find((i) => i.id === invoice);
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (!(await confirmDialog(`Put ${inv?.number} (${amount(inv?.owed, currency)} owed) on ${form.count} instalments?`))) return undefined;
    return run(async () => {
      try { await rpc('commerce', 'instalment_from_invoice', { p_invoice: invoice, p_data: form }); toast.success('Plan started'); onSaved(); } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title="Plan for an invoice" onClose={onClose}>
      <form onSubmit={submit}>
        <label>Invoice
          <select value={invoice} onChange={(e) => setInvoice(e.target.value)}>
            {invoices.map((i) => <option key={i.id} value={i.id}>{i.number} · {i.customer} · {amount(i.owed, currency)} owed</option>)}
          </select>
        </label>
        {inv && <TermsFields form={form} setForm={setForm} total={Number(inv.amount)} currency={currency} lockDown={Number(inv.amount) - Number(inv.owed)} />}
        <p className="muted small">Anything already paid on the invoice counts toward the down payment. The invoice due date moves to the last instalment.</p>
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button className="primary" disabled={busy || !inv}>Start plan</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
