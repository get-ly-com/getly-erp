import { FormEvent, Fragment, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import k from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Prepayments() {
  return <AppShell><PrepaymentsApp /></AppShell>;
}

type Option = { id: string; name: string };
type Period = { period_no: number; period_end: string; amount: number; posted: boolean };
type Prepayment = { id: string; name: string; amount: number; start_date: string; end_date: string; months: number;
  expense_account: string; source: string | null; status: string; written_off: number; released: number; remaining: number;
  posted_months: number; due_months: number; schedule: Period[] };
type Accrual = { id: string; name: string; amount: number; accrual_date: string; reversal_date: string; expense_account: string;
  status: string; template_id: string | null };
type Template = { id: string; name: string; amount: number; start_month: string; active: boolean; expense_account: string; last_accrued: string | null };
type Upcoming = { name: string; period_no: number; period_end: string; amount: number; overdue: boolean };
type Data = { prepayments: Prepayment[]; accruals: Accrual[]; templates: Template[]; upcoming: Upcoming[];
  balance_1250: number; balance_2550: number; expense_accounts: Option[]; cash_accounts: Option[]; bills: Option[] };

const STATUS: Record<string, string> = { active: 'Releasing', completed: 'Fully released', cancelled: 'Written off' };

function PrepaymentsApp() {
  const [data, setData] = useState<Data | null>(null);
  const [tab, setTab] = useState<'prepayments' | 'accruals'>('prepayments');
  const [error, setError] = useState('');
  const [through, setThrough] = useState(today());
  const [open, setOpen] = useState<string | null>(null);
  const [pForm, setPForm] = useState<null | { name: string; amount: string; start: string; months: string; expense: string; from: 'cash' | 'bill'; cash: string; bill: string; note: string }>(null);
  const [aForm, setAForm] = useState<null | { name: string; amount: string; date: string; expense: string; recurring: boolean }>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc<Data>('accounting', 'prepayments_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const act = (fn: () => Promise<void>) => run(async () => {
    try {
      await fn();
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Prepayments didn’t load" message={error} onRetry={() => { load(); }} /> : <SkeletonTable rows={4} columns={5} />}</div>;
  }

  const savePrepayment = (event: FormEvent) => {
    event.preventDefault();
    if (!pForm) return;
    return act(async () => {
      await rpc('accounting', 'create_prepayment', {
        p_name: pForm.name, p_amount: Number(pForm.amount), p_start: pForm.start, p_months: Number(pForm.months),
        p_expense_account: pForm.expense, p_cash_account: pForm.from === 'cash' ? pForm.cash : null,
        p_bill: pForm.from === 'bill' ? pForm.bill : null, p_note: pForm.note
      });
      toast.success('Prepayment recorded', { detail: 'Posted to Prepayments' });
      setPForm(null);
    });
  };

  const release = () => act(async () => {
    const n = await rpc<number>('accounting', 'release_prepayments', { p_through: through });
    toast.success(n ? `Released ${n} month${n === 1 ? '' : 's'} to expense` : 'Nothing due to release');
  });

  const cancel = async (p: Prepayment) => {
    if (!(await confirmDialog(`Write off the ${money(p.remaining)} still unreleased on ${p.name} to expense today?`))) return;
    return act(async () => {
      const left = await rpc<number>('accounting', 'cancel_prepayment', { p_prepayment: p.id, p_date: today() });
      toast.success(`Written off ${money(left)}`);
    });
  };

  const remove = async (p: Prepayment) => {
    if (!(await confirmDialog(`Delete ${p.name}? Its posting will be removed.`))) return;
    return act(async () => {
      await rpc('accounting', 'delete_prepayment', { p_prepayment: p.id });
      toast.success('Prepayment deleted');
    });
  };

  const saveAccrual = (event: FormEvent) => {
    event.preventDefault();
    if (!aForm) return;
    return act(async () => {
      if (aForm.recurring) {
        await rpc('accounting', 'create_accrual_template', { p_name: aForm.name, p_amount: Number(aForm.amount),
          p_expense_account: aForm.expense, p_start_month: aForm.date });
        toast.success('Monthly accrual set up', { detail: 'Use "Accrue month ends" to post it' });
      } else {
        await rpc('accounting', 'create_accrual', { p_name: aForm.name, p_amount: Number(aForm.amount), p_date: aForm.date,
          p_expense_account: aForm.expense, p_note: null });
        toast.success('Accrual posted', { detail: 'It reverses automatically the next day' });
      }
      setAForm(null);
    });
  };

  const runTemplates = () => act(async () => {
    const n = await rpc<number>('accounting', 'run_accrual_templates', { p_through: through });
    toast.success(n ? `Posted ${n} monthly accrual${n === 1 ? '' : 's'}` : 'All month ends already accrued');
  });

  const toggleTemplate = (t: Template) => act(async () => {
    await rpc('accounting', 'set_accrual_template_active', { p_template: t.id, p_active: !t.active });
    toast.success(t.active ? 'Paused' : 'Resumed');
  });

  const due = data.prepayments.reduce((s, p) => s + Number(p.due_months), 0);
  const endOfMonth = (() => { const d = new Date(); return new Date(d.getFullYear(), d.getMonth() + 1, 0).toISOString().slice(0, 10); })();

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Prepayments and accruals" line="Spread costs paid in advance over the months they cover, and book costs you have incurred but not yet been billed for.">
        {tab === 'prepayments'
          ? <button className="primary" onClick={() => setPForm({ name: '', amount: '', start: today(), months: '12', expense: data.expense_accounts[0]?.id || '', from: 'cash', cash: data.cash_accounts[0]?.id || '', bill: data.bills[0]?.id || '', note: '' })}>Add prepayment</button>
          : <button className="primary" onClick={() => setAForm({ name: '', amount: '', date: endOfMonth, expense: data.expense_accounts[0]?.id || '', recurring: false })}>Add accrual</button>}
      </PageHead>

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      <div className="card">
        <p>Prepayments (1250) <strong>{money(data.balance_1250)}</strong> · Accrued expenses (2550) <strong>{money(data.balance_2550)}</strong>
          {due > 0 && <> · <strong>{due}</strong> month{due === 1 ? '' : 's'} due to release</>}</p>
      </div>

      {(due > 0 || data.templates.some((t) => t.active && (!t.last_accrued || t.last_accrued < endOfMonth.slice(0, 8) + '01'))) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {due > 0 && <li><b>{due}</b> prepayment month{due === 1 ? ' is' : 's are'} due to release to expense ({money(data.upcoming.filter((u) => u.overdue).reduce((n, u) => n + Number(u.amount), 0))}). <button type="button" className="link" disabled={busy} onClick={() => { setTab('prepayments'); release(); }}>Release them</button></li>}
            {data.templates.some((t) => t.active && (!t.last_accrued || t.last_accrued < endOfMonth.slice(0, 8) + '01')) && <li>Some monthly accruals haven’t been accrued for last month end yet. <button type="button" className="link" onClick={() => setTab('accruals')}>Go to accruals</button></li>}
          </ul>
        </div>
      )}

      <div className="tabs" role="tablist" aria-label="Prepayments or accruals">
        <button type="button" role="tab" aria-selected={tab === 'prepayments'} className={tab === 'prepayments' ? 'active' : ''} onClick={() => setTab('prepayments')}>Prepayments</button>
        <button type="button" role="tab" aria-selected={tab === 'accruals'} className={tab === 'accruals' ? 'active' : ''} onClick={() => setTab('accruals')}>Accruals</button>
      </div>

      {tab === 'prepayments' && (
        <>
          <div className="card">
            <div className="report-filters">
              <label>Release through<input type="date" max={today()} value={through} onChange={(e) => setThrough(e.target.value)} /></label>
              <button className="small" disabled={busy} onClick={release}>Release due months</button>
              <span className="muted">Posts every month ending on or before this date. Safe to run again: months already posted are skipped.</span>
            </div>
          </div>

          {pForm && (
            <form className="card" onSubmit={savePrepayment}>
              <h2>Add a prepayment</h2>
              <div className="form-grid">
                <label>Name<input required maxLength={120} placeholder="Annual insurance" value={pForm.name} onChange={(e) => setPForm({ ...pForm, name: e.target.value })} /></label>
                <label>Amount<input required type="number" min="0.01" step="0.01" value={pForm.amount} onChange={(e) => setPForm({ ...pForm, amount: e.target.value })} /></label>
                <label>Cover starts<input required type="date" value={pForm.start} onChange={(e) => setPForm({ ...pForm, start: e.target.value })} /></label>
                <label>Months covered<input required type="number" min="1" max="600" step="1" value={pForm.months} onChange={(e) => setPForm({ ...pForm, months: e.target.value })} /></label>
                <label>Expense account
                  <select required value={pForm.expense} onChange={(e) => setPForm({ ...pForm, expense: e.target.value })}>
                    {data.expense_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
                  </select>
                </label>
                <label>How was it paid?
                  <select value={pForm.from} onChange={(e) => setPForm({ ...pForm, from: e.target.value as 'cash' | 'bill' })}>
                    <option value="cash">Paid from a bank account</option>
                    <option value="bill">Already on a bill (move it out of expense)</option>
                  </select>
                </label>
                {pForm.from === 'cash' ? (
                  <label>Paid from
                    <select required value={pForm.cash} onChange={(e) => setPForm({ ...pForm, cash: e.target.value })}>
                      {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
                    </select>
                  </label>
                ) : (
                  <label>Bill
                    <select required value={pForm.bill} onChange={(e) => setPForm({ ...pForm, bill: e.target.value })}>
                      {data.bills.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}
                    </select>
                  </label>
                )}
                <label>Note<input maxLength={500} value={pForm.note} onChange={(e) => setPForm({ ...pForm, note: e.target.value })} /></label>
              </div>
              <p className="muted">
                {pForm.from === 'cash' ? 'The payment goes to Prepayments, then an equal share moves to the expense account each month.'
                  : 'The amount is moved off the bill\'s expense account into Prepayments, then released back month by month. The bill must have charged that expense account.'}
              </p>
              <div className="form-actions">
                <button type="button" onClick={() => setPForm(null)}>Cancel</button>
                <button className="primary" disabled={busy}>Save</button>
              </div>
            </form>
          )}

          <div className="card table-wrap" aria-live="polite">
            <h2>Prepayments</h2>
            {data.prepayments.length === 0 ? (
              <EmptyState compact icon="money" title="No prepayments" line="Insurance, rent or subscriptions paid in advance show here." />
            ) : (
              <table className={k.collapse}>
                <thead><tr><th>Prepayment</th><th className={k.lo}>Covers</th><th className={`num ${k.lo}`}>Amount</th><th className={`num ${k.lo}`}>Released</th><th className="num">Left</th><th>Status</th><th /></tr></thead>
                <tbody>
                  {data.prepayments.map((p) => (
                    <Fragment key={p.id}>
                      <tr className={p.status === 'active' ? '' : 'muted'}>
                        <td><strong>{p.name}</strong><div className="muted">{p.expense_account}{p.source ? ` · ${p.source}` : ''}</div></td>
                        <td className={k.lo}>{formatDate(p.start_date)} – {formatDate(p.end_date)}<div className="muted">{p.posted_months} of {p.months} months released</div></td>
                        <td className={`num ${k.lo}`}>{money(p.amount)}</td>
                        <td className={`num ${k.lo}`}>{money(p.released)}</td>
                        <td className="num">{money(p.remaining)}</td>
                        <td>{STATUS[p.status]}{p.status === 'cancelled' && Number(p.written_off) > 0 && <div className="muted">{money(p.written_off)} written off</div>}
                          {Number(p.due_months) > 0 && <div className="muted">{p.due_months} due</div>}</td>
                        <td className="num">
                          <button type="button" className="ghost small" aria-expanded={open === p.id} onClick={() => setOpen(open === p.id ? null : p.id)}>{open === p.id ? 'Hide' : 'Schedule'}</button>
                          {p.status === 'active' && p.posted_months === 0 && <button type="button" className="ghost small" disabled={busy} onClick={() => remove(p)}>Delete</button>}
                          {p.status === 'active' && <button type="button" className="ghost small" disabled={busy} onClick={() => cancel(p)}>Write off</button>}
                        </td>
                      </tr>
                      {open === p.id && (
                        <tr key={`${p.id}-s`}>
                          <td colSpan={7}>
                            <table><thead><tr><th>Month</th><th>Month end</th><th className="num">Release</th><th>Posted</th></tr></thead>
                              <tbody>{(p.schedule || []).map((s) => (
                                <tr key={s.period_no}><td>{s.period_no}</td><td>{formatDate(s.period_end)}</td><td className="num">{money(s.amount)}</td><td>{s.posted ? 'Yes' : '—'}</td></tr>
                              ))}</tbody></table>
                          </td>
                        </tr>
                      )}
                    </Fragment>
                  ))}
                </tbody>
              </table>
            )}
          </div>

          {data.upcoming.length > 0 && (
            <div className="card table-wrap">
              <h2>Upcoming releases</h2>
              <table><thead><tr><th>Prepayment</th><th>Month end</th><th className="num">Amount</th><th /></tr></thead>
                <tbody>{data.upcoming.map((u, i) => (
                  <tr key={i}><td>{u.name} <span className="muted">month {u.period_no}</span></td><td>{formatDate(u.period_end)}</td>
                    <td className="num">{money(u.amount)}</td><td>{u.overdue ? 'Due now' : ''}</td></tr>
                ))}</tbody></table>
            </div>
          )}
        </>
      )}

      {tab === 'accruals' && (
        <>
          {aForm && (
            <form className="card" onSubmit={saveAccrual}>
              <h2>Add an accrual</h2>
              <div className="form-grid">
                <label>Name<input required maxLength={120} placeholder="Electricity not yet billed" value={aForm.name} onChange={(e) => setAForm({ ...aForm, name: e.target.value })} /></label>
                <label>Amount<input required type="number" min="0.01" step="0.01" value={aForm.amount} onChange={(e) => setAForm({ ...aForm, amount: e.target.value })} /></label>
                <label>Repeat
                  <select value={aForm.recurring ? 'monthly' : 'once'} onChange={(e) => setAForm({ ...aForm, recurring: e.target.value === 'monthly' })}>
                    <option value="once">Just this period</option>
                    <option value="monthly">Every month end</option>
                  </select>
                </label>
                <label>{aForm.recurring ? 'First month' : 'Period end date'}<input required type="date" value={aForm.date} onChange={(e) => setAForm({ ...aForm, date: e.target.value })} /></label>
                <label>Expense account
                  <select required value={aForm.expense} onChange={(e) => setAForm({ ...aForm, expense: e.target.value })}>
                    {data.expense_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
                  </select>
                </label>
              </div>
              <p className="muted">The cost is charged to the expense account and held in Accrued Expenses at the period end, then reversed on the next day so the real bill can be entered as normal.</p>
              <div className="form-actions">
                <button type="button" onClick={() => setAForm(null)}>Cancel</button>
                <button className="primary" disabled={busy}>Save</button>
              </div>
            </form>
          )}

          <div className="card table-wrap">
            <h2>Monthly accruals</h2>
            {data.templates.length === 0 ? (
              <p className="muted">None yet. Choose "Every month end" when adding an accrual to repeat it.</p>
            ) : (
              <>
                <div className="report-filters">
                  <label>Accrue month ends through<input type="date" max={endOfMonth} value={through} onChange={(e) => setThrough(e.target.value)} /></label>
                  <button className="small" disabled={busy} onClick={runTemplates}>Accrue month ends</button>
                  <span className="muted">Months already accrued are skipped.</span>
                </div>
                <table><thead><tr><th>Name</th><th>Expense account</th><th className="num">Each month</th><th>Since</th><th>Last accrued</th><th /></tr></thead>
                  <tbody>{data.templates.map((t) => (
                    <tr key={t.id} className={t.active ? '' : 'muted'}>
                      <td><strong>{t.name}</strong>{!t.active && <span className="muted"> paused</span>}</td>
                      <td>{t.expense_account}</td>
                      <td className="num">{money(t.amount)}</td>
                      <td>{formatDate(t.start_month)}</td>
                      <td>{t.last_accrued ? formatDate(t.last_accrued) : '—'}</td>
                      <td className="num"><button type="button" className="ghost small" disabled={busy} onClick={() => toggleTemplate(t)}>{t.active ? 'Pause' : 'Resume'}</button></td>
                    </tr>
                  ))}</tbody></table>
              </>
            )}
          </div>

          <div className="card table-wrap">
            <h2>Accruals</h2>
            {data.accruals.length === 0 ? (
              <EmptyState compact icon="money" title="No accruals" line="Costs you have incurred at a period end but not yet been billed for show here." />
            ) : (
              <table className={k.collapse}><thead><tr><th>Accrual</th><th>Period end</th><th className={k.lo}>Reverses on</th><th className="num">Amount</th><th>Status</th></tr></thead>
                <tbody>{data.accruals.map((a) => (
                  <tr key={a.id}>
                    <td><strong>{a.name}</strong><div className="muted">{a.expense_account}{a.template_id ? ' · monthly' : ''}</div></td>
                    <td>{formatDate(a.accrual_date)}</td>
                    <td className={k.lo}>{formatDate(a.reversal_date)}</td>
                    <td className="num">{money(a.amount)}</td>
                    <td>{a.status === 'reversed' ? 'Reversed' : a.status === 'accrued' ? 'Accrued' : 'Accrued, reversal scheduled'}</td>
                  </tr>
                ))}</tbody></table>
            )}
          </div>
        </>
      )}
    </div>
  );
}
