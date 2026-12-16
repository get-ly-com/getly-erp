import { useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead, StatusPill } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { Tabs, useAccountingData, useAction } from '@/components/IndustryKit';
import { confirmDialog } from '@/components/ConfirmDialog';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import kit from '@/styles/accounting.module.css';

// Ask for budget money, either as an amount with a reason or zero-based (every item listed from nothing), and decide on requests.
export default function BudgetRequests() {
  return <AppShell><RequestsApp /></AppShell>;
}

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const STATUS: Record<string, string> = { draft: 'Draft', sent: 'Waiting for a decision', approved: 'Approved', declined: 'Declined' };
type Item = { item: string; qty: string; unit_cost: string; why: string };
const blankItem = (): Item => ({ item: '', qty: '1', unit_cost: '', why: '' });

function RequestsApp() {
  const { data, error, reload } = useAccountingData<any>('budget_requests_list');
  const { busy, act } = useAction(reload);
  const [tab, setTab] = useState<'waiting' | 'all'>('waiting');
  const [form, setForm] = useState<any | null>(null);

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Budget requests didn’t load" message={error} onRetry={reload} /> : <SkeletonTable rows={5} columns={5} />}</div>;

  const toDecide = data.requests.filter((r: any) => r.can_decide);
  const list = tab === 'waiting' ? data.requests.filter((r: any) => r.status === 'sent' || (r.status === 'draft' && r.mine)) : data.requests;
  const newRequest = (method: 'increment' | 'zero_based') => setForm({ method, title: '', fiscal_year: Number(today().slice(0, 4)) + (method === 'zero_based' ? 1 : 0), account_id: '', cost_center_id: '', month: '', amount: '', justification: '', basis: [blankItem()] });
  const edit = (r: any) => setForm({ ...r, cost_center_id: r.cost_center_id || '', month: r.month || '', basis: r.basis.length ? r.basis.map((b: any) => ({ ...b, qty: String(b.qty), unit_cost: String(b.unit_cost) })) : [blankItem()] });

  const decide = async (r: any, approve: boolean) => {
    if (approve) {
      if (!(await confirmDialog(`Approve ${money(r.amount)} for ${r.account} in ${r.fiscal_year}? It is added to that year’s budget.`))) return;
      act(() => rpc('accounting', 'budget_request_decide', { p_id: r.id, p_approve: true, p_note: null }), 'Approved and added to the budget');
    } else {
      const note = window.prompt('Why is it declined?');
      if (note) act(() => rpc('accounting', 'budget_request_decide', { p_id: r.id, p_approve: false, p_note: note }), 'Declined');
    }
  };

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Budget requests" line="Ask for budget money with a reason, or build it up item by item from zero. Owners and admins decide.">
        <button onClick={() => newRequest('increment')}>Ask for an amount</button>
        <button className="primary" onClick={() => newRequest('zero_based')}>Build from zero</button>
      </PageHead>
      {error && <ErrorNotice message={error} onRetry={reload} />}
      {toDecide.length > 0 && (
        <div className={`card ${kit.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul><li>{toDecide.length} request{toDecide.length === 1 ? ' is' : 's are'} waiting for your decision, {money(toDecide.reduce((s: number, r: any) => s + Number(r.amount), 0))} in total.</li></ul>
        </div>
      )}
      {form && <RequestForm data={data} form={form} setForm={setForm} busy={busy}
        save={(send) => act(() => rpc('accounting', 'budget_request_save', { p_data: toPayload(form), p_send: send }), send ? 'Request sent' : 'Draft saved').then((r) => r && setForm(null))} />}
      <Tabs value={tab} onChange={setTab} options={[['waiting', 'Open'], ['all', 'All']]} />
      {list.length === 0 ? (
        <div className="card"><EmptyState icon="analytics" title="No open requests" line="Ask for budget money here. Approved money goes straight into that year’s budget." /></div>
      ) : list.map((r: any) => (
        <div key={r.id} className="card">
          <div className="row" style={{ justifyContent: 'space-between', flexWrap: 'wrap', gap: 8 }}>
            <strong>{r.title}</strong>
            <StatusPill status={r.status} label={STATUS[r.status]} />
          </div>
          <p className="small">{money(r.amount)} · {r.account}{r.department ? ` · ${r.department}` : ''} · {r.month ? `${MONTHS[r.month - 1]} ${r.fiscal_year}` : `spread over ${r.fiscal_year}`} · {r.method === 'zero_based' ? 'Built from zero' : 'Amount with a reason'}</p>
          {r.justification && <p className="small muted">{r.justification}</p>}
          {r.method === 'zero_based' && r.basis.length > 0 && (
            <table className="small"><thead><tr><th>Item</th><th className="num">How many</th><th className="num">Each</th><th className="num">Total</th><th>Why it is needed</th></tr></thead>
              <tbody>{r.basis.map((b: any, i: number) => <tr key={i}><td>{b.item}</td><td className="num">{b.qty}</td><td className="num">{money(b.unit_cost)}</td><td className="num">{money(Number(b.qty) * Number(b.unit_cost))}</td><td>{b.why}</td></tr>)}</tbody></table>
          )}
          {r.decision_note && <p className="small">Decision note: {r.decision_note}</p>}
          <p className="muted small">{r.sent_at ? `Sent ${formatDate(r.sent_at)}` : `Started ${formatDate(r.created_at)}`}{r.decided_at ? ` · decided ${formatDate(r.decided_at)}` : ''}</p>
          <div className="row" style={{ gap: 6 }}>
            {r.can_decide && <><button className="small primary" disabled={busy} onClick={() => decide(r, true)}>Approve</button><button className="small" disabled={busy} onClick={() => decide(r, false)}>Decline</button></>}
            {r.mine && r.status === 'draft' && <button className="small" onClick={() => edit(r)}>Edit</button>}
            {r.mine && (r.status === 'draft' || r.status === 'sent') && <button className="small ghost" disabled={busy}
              onClick={async () => (await confirmDialog(`Withdraw “${r.title}”?`)) && act(() => rpc('accounting', 'budget_request_withdraw', { p_id: r.id }), 'Withdrawn')}>Withdraw</button>}
          </div>
        </div>
      ))}
    </div>
  );
}

const toPayload = (f: any) => ({
  id: f.id || null, title: f.title, fiscal_year: Number(f.fiscal_year), account_id: f.account_id, cost_center_id: f.cost_center_id || null,
  method: f.method, month: f.month ? Number(f.month) : null, amount: f.method === 'zero_based' ? null : Number(f.amount),
  justification: f.justification, basis: f.method === 'zero_based' ? f.basis.filter((b: Item) => b.item.trim()).map((b: Item) => ({ ...b, qty: Number(b.qty), unit_cost: Number(b.unit_cost) })) : []
});

function RequestForm({ data, form, setForm, busy, save }: { data: any; form: any; setForm: (f: any) => void; busy: boolean; save: (send: boolean) => void }) {
  const zero = form.method === 'zero_based';
  const items: Item[] = form.basis;
  const setItem = (i: number, patch: Partial<Item>) => setForm({ ...form, basis: items.map((b, k) => (k === i ? { ...b, ...patch } : b)) });
  const total = items.reduce((s, b) => s + (Number(b.qty) || 0) * (Number(b.unit_cost) || 0), 0);
  return (
    <form className="card" onSubmit={(e) => { e.preventDefault(); save(true); }}>
      <h2>{zero ? 'Build a budget from zero' : 'Ask for an amount'}</h2>
      {zero && <p className="muted small">Start from nothing: list everything the money is for, with a reason for each item. The amount is the sum of the items.</p>}
      <div className="form-grid">
        <label>What is it for<input required maxLength={160} value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} /></label>
        <label>Year<input required type="number" min="2000" max="2100" value={form.fiscal_year} onChange={(e) => setForm({ ...form, fiscal_year: e.target.value })} /></label>
        <label>Account<select required value={form.account_id} onChange={(e) => setForm({ ...form, account_id: e.target.value })}><option value="">Choose…</option>
          {data.accounts.map((a: any) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}</select></label>
        {data.departments.length > 0 && <label>Department<select value={form.cost_center_id} onChange={(e) => setForm({ ...form, cost_center_id: e.target.value })}><option value="">None</option>
          {data.departments.map((d: any) => <option key={d.id} value={d.id}>{d.name}</option>)}</select></label>}
        <label>When<select value={form.month} onChange={(e) => setForm({ ...form, month: e.target.value })}><option value="">Spread over the year</option>
          {MONTHS.map((m, i) => <option key={m} value={i + 1}>{m}</option>)}</select></label>
        {!zero && <label>Amount<input required type="number" min="0.01" step="0.01" value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} /></label>}
      </div>
      <label>{zero ? 'Anything else to know (optional)' : 'Why the money is needed'}<textarea maxLength={2000} value={form.justification || ''} onChange={(e) => setForm({ ...form, justification: e.target.value })} /></label>
      {zero && (
        <>
          <h3>Items</h3>
          {items.map((b, i) => (
            <div key={i} className="form-grid">
              <label>Item<input value={b.item} onChange={(e) => setItem(i, { item: e.target.value })} /></label>
              <label>How many<input type="number" min="0" step="any" value={b.qty} onChange={(e) => setItem(i, { qty: e.target.value })} /></label>
              <label>Cost each<input type="number" min="0" step="0.01" value={b.unit_cost} onChange={(e) => setItem(i, { unit_cost: e.target.value })} /></label>
              <label>Why it is needed<input value={b.why} onChange={(e) => setItem(i, { why: e.target.value })} /></label>
              <button type="button" className="small" disabled={items.length === 1} onClick={() => setForm({ ...form, basis: items.filter((_, k) => k !== i) })}>Remove</button>
            </div>
          ))}
          <button type="button" onClick={() => setForm({ ...form, basis: [...items, blankItem()] })}>Add an item</button>
          <p><strong>Total {money(total)}</strong></p>
        </>
      )}
      <div className="form-actions">
        <button type="button" onClick={() => setForm(null)}>Cancel</button>
        <button type="button" disabled={busy} onClick={() => save(false)}>Save as draft</button>
        <button className="primary" disabled={busy}>Send for a decision</button>
      </div>
    </form>
  );
}
