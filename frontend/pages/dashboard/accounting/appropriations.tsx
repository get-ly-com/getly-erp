import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { Amount, PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { CompareBars } from '@/components/ui/DataViz';
import k from '@/styles/accounting.module.css';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Public sector budget control: a budget per fund and account for each fiscal year. Purchase orders hold
// (commit) money when they are sent for approval, and the database refuses orders beyond what is left.
export default function Appropriations() {
  return <AppShell><AppropriationsApp /></AppShell>;
}

const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

function AppropriationsApp() {
  const [fy, setFy] = useState<number | null>(null);
  const [data, setData] = useState<any | null>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState<any | null>(null);
  const [amending, setAmending] = useState<any | null>(null);
  const [settings, setSettings] = useState<any | null>(null);
  const { busy, run } = useSubmit();

  const load = async (year = fy) => {
    try {
      const result = await rpc('accounting', 'ps_budget_report', { p_fy: year });
      setData(result);
      if (year === null) setFy(result.fiscal_year);
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const pickYear = (year: number) => { setFy(year); setData(null); load(year); };

  const saveLine = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('accounting', 'ps_appropriation_save', { p_data: { ...adding, fiscal_year: fy } });
        toast.success('Budget line added');
        setAdding(null);
        await load();
      } catch (err: any) { toast.error('Could not add the budget line', { detail: err.message }); }
    });
  };

  const amend = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const change = Number(amending.change || 0) * (amending.direction === 'cut' ? -1 : 1);
        await rpc('accounting', 'ps_appropriation_amend', { p_id: amending.id, p_change: change, p_reason: amending.reason });
        toast.success('Budget amended', { detail: amending.account });
        setAmending(null);
        await load();
      } catch (err: any) { toast.error('Could not amend the budget', { detail: err.message }); }
    });
  };

  const saveSettings = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('accounting', 'ps_settings_save', { p_data: settings });
        toast.success('Budget control saved');
        setSettings(null);
        setData(null);
        await load(null);
      } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
    });
  };

  const lines: any[] = data?.lines || [];
  const sum = (key: string) => lines.reduce((n, l) => n + Number(l[key] || 0), 0);
  const s = data?.settings;
  const usedPct = (l: any) => Number(l.budget) > 0 ? Math.round(((Number(l.committed) + Number(l.spent)) / Number(l.budget)) * 100) : 0;
  const over = lines.filter((l) => usedPct(l) > 100);
  const near = lines.filter((l) => { const u = usedPct(l); return u >= 90 && u <= 100; });
  const unbudgeted: any[] = data?.unbudgeted || [];

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Appropriations" line="The approved budget for each fund and cost line, what purchase orders have already committed, what is spent and what is left.">
        {data?.can_edit && <button onClick={() => setSettings({ ...s })}>Budget control</button>}
        {data?.can_edit && data.funds.length > 0 && <button className="primary" onClick={() => setAdding({ fund_id: data.funds[0].id, account_id: '' })}>Add budget line</button>}
      </PageHead>
      {error && <ErrorNotice title="Appropriations didn’t load" message={error} onRetry={() => load()} />}

      {data && (
        <div className="form-grid no-print">
          <label>Fiscal year
            <select value={fy ?? ''} onChange={(e) => pickYear(Number(e.target.value))}>
              {[-2, -1, 0, 1, 2].map((d) => { const y = (data.fiscal_year as number) + d; return <option key={y} value={y}>{y} (from {formatDate(`${y}-${String(s.fy_start_month).padStart(2, '0')}-01`)})</option>; })}
            </select>
          </label>
          <div className="actions" style={{ alignItems: 'end' }}>
            <span className={`badge ${s.control_on ? 'success' : ''}`}>{s.control_on ? (s.block_overspend ? 'Budget control on: overspending is refused' : 'Budget control on: overspending is recorded') : 'Budget control off'}</span>
            <button onClick={() => window.print()}>Print</button>
          </div>
        </div>
      )}

      {!data ? (error ? null : <SkeletonTable rows={5} columns={7} />) : data.funds.length === 0 ? (
        <div className="card"><EmptyState icon="money" title="Add a fund first" line="Each budget belongs to a fund, such as the general fund or a ring-fenced grant." action={{ label: 'Go to funds', href: '/dashboard/accounting/funds' }} /></div>
      ) : lines.length === 0 ? (
        <div className="card"><EmptyState icon="money" title={`No budget for ${fy} yet`} line="Add a line for each fund and cost account the budget covers."
          action={data.can_edit ? { label: 'Add budget line', onClick: () => setAdding({ fund_id: data.funds[0].id, account_id: '' }) } : undefined} /></div>
      ) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted small">Budget</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}><Amount value={sum('budget')} /></strong></div>
            <div className="card"><span className="muted small">Committed by orders</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}><Amount value={sum('committed')} /></strong></div>
            <div className="card"><span className="muted small">Spent</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}><Amount value={sum('spent')} /></strong></div>
            <div className="card"><span className="muted small">Available</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}><Amount value={sum('available')} /></strong></div>
          </div>
          {(over.length > 0 || near.length > 0 || unbudgeted.length > 0) && (
            <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
              <strong>Needs attention</strong>
              <ul>
                {over.length > 0 && <li><b>{over.length}</b> {over.length === 1 ? 'budget line is' : 'budget lines are'} over budget: {over.slice(0, 3).map((l) => `${l.fund}: ${l.account}`).join(', ')}{over.length > 3 ? '…' : ''}. Amend the budget or hold further orders.</li>}
                {near.length > 0 && <li><b>{near.length}</b> {near.length === 1 ? 'line has' : 'lines have'} used 90% or more of the budget.</li>}
                {unbudgeted.length > 0 && <li><b>{unbudgeted.length}</b> fund {unbudgeted.length === 1 ? 'account has' : 'accounts have'} spending with no budget line. {data.can_edit && <button type="button" className="link" onClick={() => setAdding({ fund_id: data.funds[0].id, account_id: '' })}>Add a budget line</button>}</li>}
              </ul>
            </div>
          )}
          {lines.length > 1 && (
            <div className="card">
              <h2>Budget used by line</h2>
              <CompareBars rows={[...lines].sort((a, b) => usedPct(b) - usedPct(a)).slice(0, 8).map((l) => { const u = usedPct(l); return { label: `${l.fund}: ${l.account}`, pct: u, tone: u > 100 ? 'danger' : u >= 90 ? 'warn' : 'good' }; })}
                note="Committed plus spent, as a share of the budget. The eight most used lines; the full list is in the table below." />
            </div>
          )}
          <div className="card table-wrap">
            <h2>Fund accounting, fiscal year {fy}</h2>
            <table className={k.collapse}>
              <thead><tr><th>Fund</th><th>Cost line</th><th className={k.lo}>Adopted</th><th className={k.lo}>Changes</th><th>Budget</th><th>Committed</th><th>Spent</th><th>Available</th><th>Used</th><th className="no-print" /></tr></thead>
              <tbody>
                {lines.map((l) => {
                  const used = usedPct(l);
                  return (
                    <tr key={l.id}>
                      <td>{l.fund}</td>
                      <td>{l.account}{l.label && <div className="muted small">{l.label}</div>}</td>
                      <td className={k.lo}><Amount value={l.original} /></td>
                      <td className={k.lo} title={l.amendments.map((m: any) => `${m.change > 0 ? '+' : ''}${m.change}: ${m.reason}`).join('\n')}><Amount value={l.amended} blankZero /></td>
                      <td><Amount value={l.budget} /></td>
                      <td><Amount value={l.committed} blankZero /></td>
                      <td><Amount value={l.spent} blankZero /></td>
                      <td><Amount value={l.available} strong /></td>
                      <td><span className={`badge ${used > 100 ? 'danger' : used >= 90 ? 'warning' : ''}`}>{used}%{used > 100 ? ' over' : used >= 90 ? ' near limit' : ''}</span></td>
                      <td className="no-print">{data.can_edit && <button className="ghost small" aria-label={`Amend ${l.fund}: ${l.account}`} onClick={() => setAmending({ id: l.id, account: `${l.fund}: ${l.account}`, direction: 'add', change: '', reason: '' })}>Amend</button>}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
            <p className="muted small">Committed is money held by purchase orders waiting for approval, approved, or billed with the bill still a draft. It becomes spent when the bill is posted, and is released if the order is rejected.</p>
          </div>
        </>
      )}

      {data && data.unbudgeted.length > 0 && (
        <div className="card table-wrap">
          <h2>Fund spending with no budget line</h2>
          <table>
            <thead><tr><th>Fund</th><th>Account</th><th>Spent</th></tr></thead>
            <tbody>{data.unbudgeted.map((u: any, i: number) => <tr key={i}><td>{u.fund}</td><td>{u.account}</td><td><Amount value={u.spent} /></td></tr>)}</tbody>
          </table>
        </div>
      )}

      {data && data.open_orders.length > 0 && (
        <div className="card table-wrap">
          <h2>Open commitments</h2>
          <table>
            <thead><tr><th>Order</th><th>Date</th><th>Status</th><th>Fund</th><th>Amount</th></tr></thead>
            <tbody>{data.open_orders.map((o: any, i: number) => (
              <tr key={i}><td><Link href="/dashboard/accounting/purchase-orders">{o.po_number}</Link></td><td>{formatDate(o.order_date)}</td><td><span className="badge">{o.status === 'billed' ? 'Bill in draft' : o.status === 'pending' ? 'Waiting for approval' : 'Approved'}</span></td><td>{o.fund}</td><td><Amount value={o.amount} /></td></tr>
            ))}</tbody>
          </table>
        </div>
      )}

      {data && data.recent_checks.length > 0 && (
        <div className="card table-wrap no-print">
          <h2>Recent budget checks</h2>
          <table>
            <thead><tr><th>When</th><th>For</th><th>Fund</th><th>Amount</th><th>Was available</th><th>Result</th></tr></thead>
            <tbody>{data.recent_checks.map((c: any, i: number) => (
              <tr key={i}><td className="small">{new Date(c.checked_at).toLocaleString()}</td><td>{c.source === 'purchase_order' ? 'Order' : 'Grant payment'} {c.ref}</td><td>{c.fund}</td><td><Amount value={c.amount} /></td><td><Amount value={c.available} /></td>
                <td><span className={`badge ${c.result === 'ok' ? 'success' : 'warning'}`}>{c.result === 'ok' ? 'Within budget' : c.result === 'over' ? 'Over budget, allowed' : 'No budget line, allowed'}</span></td></tr>
            ))}</tbody>
          </table>
          <p className="muted small">Refused orders are not saved, so they don’t appear here. The person sending the order sees the reason straight away.</p>
        </div>
      )}

      {adding && data && (
        <Modal title={`New budget line for ${fy}`} onClose={() => setAdding(null)}>
          <form className="stack" onSubmit={saveLine}>
            <label>Fund<select required value={adding.fund_id} onChange={(e) => setAdding({ ...adding, fund_id: e.target.value })}>{data.funds.map((f: any) => <option key={f.id} value={f.id}>{f.name}</option>)}</select></label>
            <label>Cost or asset account<select required value={adding.account_id} onChange={(e) => setAdding({ ...adding, account_id: e.target.value })}><option value="">Pick an account</option>{data.accounts.map((a: any) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}</select></label>
            <label>Label<input value={adding.label || ''} onChange={(e) => setAdding({ ...adding, label: e.target.value })} placeholder="Road maintenance" /></label>
            <label>Adopted budget<input required type="number" min="0" step="0.01" value={adding.original || ''} onChange={(e) => setAdding({ ...adding, original: e.target.value })} /></label>
            <div className="actions"><button type="button" onClick={() => setAdding(null)}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Add'}</button></div>
          </form>
        </Modal>
      )}

      {amending && (
        <Modal title={`Amend ${amending.account}`} onClose={() => setAmending(null)}>
          <form className="stack" onSubmit={amend}>
            <label>Change<select value={amending.direction} onChange={(e) => setAmending({ ...amending, direction: e.target.value })}><option value="add">Add money (supplementary budget)</option><option value="cut">Take money away</option></select></label>
            <label>Amount<input required type="number" min="0.01" step="0.01" value={amending.change} onChange={(e) => setAmending({ ...amending, change: e.target.value })} /></label>
            <label>Reason<input required value={amending.reason} onChange={(e) => setAmending({ ...amending, reason: e.target.value })} placeholder="Council resolution 2026/14" /></label>
            <p className="muted small">Every change is kept with who made it and why. A cut can’t take the line below what is already committed and spent.</p>
            <div className="actions"><button type="button" onClick={() => setAmending(null)}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save change'}</button></div>
          </form>
        </Modal>
      )}

      {settings && (
        <Modal title="Budget control" onClose={() => setSettings(null)}>
          <form className="stack" onSubmit={saveSettings}>
            <label className="checkbox"><input type="checkbox" checked={!!settings.control_on} onChange={(e) => setSettings({ ...settings, control_on: e.target.checked })} /> Check purchase orders against the budget when they are sent for approval</label>
            <label className="checkbox"><input type="checkbox" checked={!!settings.block_overspend} onChange={(e) => setSettings({ ...settings, block_overspend: e.target.checked })} /> Refuse orders that go past what is left (otherwise allow them and record it)</label>
            <label className="checkbox"><input type="checkbox" checked={!!settings.require_appropriation} onChange={(e) => setSettings({ ...settings, require_appropriation: e.target.checked })} /> Refuse fund lines that have no budget for that account</label>
            <label>Fiscal year starts in<select value={settings.fy_start_month} onChange={(e) => setSettings({ ...settings, fy_start_month: Number(e.target.value) })}>{MONTHS.map((m, i) => <option key={m} value={i + 1}>{m}</option>)}</select></label>
            <p className="muted small">Only order lines with a fund’s cost center are checked. Pick the fund on each line of the <Link href="/dashboard/accounting/purchase-orders">purchase order</Link>. These rules are yours to set; Getly does not apply any law for you.</p>
            <div className="actions"><button type="button" onClick={() => setSettings(null)}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}
