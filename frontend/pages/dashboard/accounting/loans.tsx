import { FormEvent, Fragment, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import k from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Loans you give out. A product sets the interest method (flat or reducing balance), the rate,
// the number of repayments and how often they fall due. Paying a loan out moves money from the
// bank to Loans Receivable; each repayment is split into interest (Interest Income) and principal.

export default function Loans() {
  return <AppShell><LoansApp /></AppShell>;
}

type Option = { id: string; name: string };
type Product = { id: string; name: string; method: 'flat' | 'reducing'; annual_rate: number; term_count: number; frequency: string; active: boolean };
type Loan = { id: string; number: number; borrower: string; product: string; principal: number; method: string; annual_rate: number; term_count: number;
  frequency: string; status: 'pending' | 'active' | 'closed'; disbursed_on: string | null; first_due: string; principal_left: number; owed: number; overdue: number; next_due: string | null };
type Data = { products: Product[]; loans: Loan[]; cash_accounts: Option[]; contacts: Option[]; ledger: number };
type Detail = { schedule: { n: number; due_date: string; principal_due: number; interest_due: number; principal_paid: number; interest_paid: number }[];
  repayments: { paid_on: string; amount: number; principal: number; interest: number; reference: string | null }[] };

const FREQ: Record<string, string> = { weekly: 'weekly', fortnightly: 'every 2 weeks', monthly: 'monthly' };
const METHOD: Record<string, string> = { flat: 'Flat', reducing: 'Reducing balance' };

function LoansApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [product, setProduct] = useState<null | { name: string; method: string; annual_rate: string; term_count: string; frequency: string }>(null);
  const [loan, setLoan] = useState<null | { product_id: string; contact_id: string; principal: string; first_due: string }>(null);
  const [payout, setPayout] = useState<null | { loan: Loan; date: string; cash: string }>(null);
  const [repay, setRepay] = useState<null | { loan: Loan; amount: string; date: string; cash: string; reference: string }>(null);
  const [open, setOpen] = useState<{ id: string; detail: Detail | null } | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try { setData(await rpc<Data>('accounting', 'loans_overview')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);
  const act = (fn: () => Promise<void>) => run(async () => {
    try { setError(''); await fn(); await load(); if (open) setOpen({ id: open.id, detail: await rpc<Detail>('accounting', 'loan_detail', { p_loan: open.id }) }); }
    catch (err: any) { setError(err.message); }
  });

  const saveProduct = (e: FormEvent) => { e.preventDefault(); act(async () => {
    await rpc('accounting', 'save_loan_product', { p_id: null, p_data: product }); toast.success('Loan product added'); setProduct(null);
  }); };
  const saveLoan = (e: FormEvent) => { e.preventDefault(); act(async () => {
    await rpc('accounting', 'create_loan', { p_data: loan }); toast.success('Loan created with its repayment schedule', { detail: 'Pay it out when the money leaves the bank' }); setLoan(null);
  }); };
  const savePayout = async (e: FormEvent) => { e.preventDefault(); if (!payout) return;
    if (!(await confirmDialog(`Pay out ${money(payout.loan.principal)} to ${payout.loan.borrower}? This posts to your books.`))) return;
    act(async () => {
      await rpc('accounting', 'disburse_loan', { p_loan: payout.loan.id, p_date: payout.date, p_cash_account: payout.cash });
      toast.success(`Loan ${payout.loan.number} paid out`, { detail: 'Bank down, Loans Receivable up' }); setPayout(null);
    });
  };
  const saveRepay = (e: FormEvent) => { e.preventDefault(); if (!repay) return; act(async () => {
    const r = await rpc<{ principal: number; interest: number }>('accounting', 'record_loan_repayment', { p_loan: repay.loan.id, p_amount: Number(repay.amount),
      p_date: repay.date, p_cash_account: repay.cash, p_reference: repay.reference });
    toast.success(`Repayment recorded: ${money(Number(r.principal) + Number(r.interest))}`, { detail: `Interest ${money(r.interest)}, principal ${money(r.principal)}` }); setRepay(null);
  }); };
  const showDetail = async (id: string) => {
    if (open?.id === id) { setOpen(null); return; }
    setOpen({ id, detail: null });
    try { setOpen({ id, detail: await rpc<Detail>('accounting', 'loan_detail', { p_loan: id }) }); } catch (err: any) { setError(err.message); setOpen(null); }
  };

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Loans didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={5} columns={6} />}</div>;

  const active = data.loans.filter((l) => l.status === 'active');
  const outstanding = active.reduce((n, l) => n + Number(l.principal_left), 0);
  const products = data.products.filter((p) => p.active);
  const cash = data.cash_accounts[0]?.id || '';
  const late = active.filter((l) => Number(l.overdue) > 0);
  const pending = data.loans.filter((l) => l.status === 'pending');
  const ledgerOff = Math.abs(outstanding - Number(data.ledger)) >= 0.005;

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Loans" line="Loans you give out, their repayment schedules and what has been paid. Repayments pay the oldest instalment first, interest before principal.">
        <button onClick={() => setProduct({ name: '', method: 'reducing', annual_rate: '', term_count: '12', frequency: 'monthly' })}>Add product</button>
        {products.length > 0 && <button className="primary" onClick={() => setLoan({ product_id: products[0].id, contact_id: '', principal: '', first_due: '' })}>New loan</button>}
      </PageHead>
      {error && <ErrorNotice message={error} />}
      {(late.length > 0 || pending.length > 0 || ledgerOff) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {late.length > 0 && <li>{late.length} loan{late.length === 1 ? ' has' : 's have'} overdue repayments ({money(late.reduce((n, l) => n + Number(l.overdue), 0))}): {late.map((l) => `${l.number} ${l.borrower}`).join(', ')}</li>}
            {pending.length > 0 && <li>{pending.length} loan{pending.length === 1 ? ' is' : 's are'} created but not paid out yet</li>}
            {ledgerOff && <li>Principal outstanding ({money(outstanding)}) does not match Loans Receivable ({money(data.ledger)})</li>}
          </ul>
        </div>
      )}

      <div className="stats">
        <div className="card"><span className="muted small">Loans out</span><strong>{active.length}</strong></div>
        <div className="card"><span className="muted small">Principal outstanding</span><strong>{money(outstanding)}</strong>
          <span className="muted small">{Math.abs(outstanding - Number(data.ledger)) < 0.005 ? 'Matches Loans Receivable' : `Loans Receivable shows ${money(data.ledger)}`}</span></div>
        <div className="card"><span className="muted small">Overdue now</span><strong>{money(active.reduce((n, l) => n + Number(l.overdue), 0))}</strong></div>
      </div>

      {data.products.length > 0 && (
        <div className="card">
          <strong>Products</strong>
          {data.products.map((p) => <div key={p.id} className="small">{p.name} · {METHOD[p.method]} {Number(p.annual_rate)}% a year · {p.term_count} repayments {FREQ[p.frequency]}{p.active ? '' : ' · retired'}</div>)}
        </div>
      )}

      {product && (
        <form className="card" onSubmit={saveProduct}>
          <h2>Add a loan product</h2>
          <div className="form-grid">
            <label>Name<input required maxLength={120} placeholder="Business loan 12 months" value={product.name} onChange={(e) => setProduct({ ...product, name: e.target.value })} /></label>
            <label>Interest method<select value={product.method} onChange={(e) => setProduct({ ...product, method: e.target.value })}>
              <option value="reducing">Reducing balance (interest on what is still owed)</option>
              <option value="flat">Flat (interest on the original amount)</option></select></label>
            <label>Interest rate (% a year)<input required type="number" min="0" max="200" step="0.01" value={product.annual_rate} onChange={(e) => setProduct({ ...product, annual_rate: e.target.value })} /></label>
            <label>Number of repayments<input required type="number" min="1" max="520" value={product.term_count} onChange={(e) => setProduct({ ...product, term_count: e.target.value })} /></label>
            <label>Repayments due<select value={product.frequency} onChange={(e) => setProduct({ ...product, frequency: e.target.value })}>
              <option value="weekly">Every week</option><option value="fortnightly">Every 2 weeks</option><option value="monthly">Every month</option></select></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setProduct(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
        </form>
      )}

      {loan && (
        <form className="card" onSubmit={saveLoan}>
          <h2>New loan</h2>
          <div className="form-grid">
            <label>Product<select value={loan.product_id} onChange={(e) => setLoan({ ...loan, product_id: e.target.value })}>
              {products.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
            <label>Borrower<select required value={loan.contact_id} onChange={(e) => setLoan({ ...loan, contact_id: e.target.value })}>
              <option value="">Choose a contact</option>{data.contacts.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
            <label>Amount<input required type="number" min="0.01" step="0.01" value={loan.principal} onChange={(e) => setLoan({ ...loan, principal: e.target.value })} /></label>
            <label>First repayment due<input required type="date" value={loan.first_due} onChange={(e) => setLoan({ ...loan, first_due: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setLoan(null)}>Cancel</button><button className="primary" disabled={busy}>Create loan</button></div>
        </form>
      )}

      {payout && (
        <form className="card" onSubmit={savePayout}>
          <h2>Pay out loan {payout.loan.number} to {payout.loan.borrower}</h2>
          <div className="form-grid">
            <label>Date paid out<input required type="date" max={today()} value={payout.date} onChange={(e) => setPayout({ ...payout, date: e.target.value })} /></label>
            <label>From bank account<select required value={payout.cash} onChange={(e) => setPayout({ ...payout, cash: e.target.value })}>
              {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setPayout(null)}>Cancel</button><button className="primary" disabled={busy}>Pay out {money(payout.loan.principal)}</button></div>
        </form>
      )}

      {repay && (
        <form className="card" onSubmit={saveRepay}>
          <h2>Repayment on loan {repay.loan.number} from {repay.loan.borrower}</h2>
          <p className="muted">Still owed {money(repay.loan.owed)}{Number(repay.loan.overdue) > 0 ? `, of which ${money(repay.loan.overdue)} is overdue` : ''}</p>
          <div className="form-grid">
            <label>Amount<input required type="number" min="0.01" step="0.01" max={Number(repay.loan.owed)} value={repay.amount} onChange={(e) => setRepay({ ...repay, amount: e.target.value })} /></label>
            <label>Date<input required type="date" max={today()} value={repay.date} onChange={(e) => setRepay({ ...repay, date: e.target.value })} /></label>
            <label>Into bank account<select required value={repay.cash} onChange={(e) => setRepay({ ...repay, cash: e.target.value })}>
              {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></label>
            <label>Reference<input maxLength={120} value={repay.reference} onChange={(e) => setRepay({ ...repay, reference: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setRepay(null)}>Cancel</button><button className="primary" disabled={busy}>Record repayment</button></div>
        </form>
      )}

      {data.loans.length === 0 ? (
        <EmptyState title={products.length ? 'No loans yet' : 'Add a loan product first'} line="A product sets the interest method, rate, number of repayments and how often they are due. Then create a loan for a borrower from your contacts." />
      ) : (
        <div className="card table-wrap">
          <table className={k.collapse}>
            <thead><tr><th>Loan</th><th>Borrower</th><th className={`num ${k.lo}`}>Amount</th><th className="num">Principal left</th><th className="num">Overdue</th><th className={k.lo}>Next due</th><th></th></tr></thead>
            <tbody>
              {data.loans.map((l) => (
                <Fragment key={l.id}>
                  <tr className={l.status === 'closed' ? 'muted' : ''}>
                    <td><strong>{l.number}</strong> <span className="muted small">{l.product}</span><div className="muted small">{METHOD[l.method]} {Number(l.annual_rate)}% · {l.term_count} {FREQ[l.frequency]}</div></td>
                    <td>{l.borrower}</td>
                    <td className={`num ${k.lo}`}>{money(l.principal)}</td>
                    <td className="num">{l.status === 'pending' ? <span className="badge">Not paid out</span> : money(l.principal_left)}</td>
                    <td className="num">{l.status === 'active' && Number(l.overdue) > 0 ? <strong>{money(l.overdue)}</strong> : '—'}</td>
                    <td className={k.lo}>{l.status === 'closed' ? 'Paid off' : l.next_due ? formatDate(l.next_due) : '—'}</td>
                    <td className="num">
                      <button type="button" className="ghost small" onClick={() => showDetail(l.id)} aria-expanded={open?.id === l.id}>{open?.id === l.id ? 'Hide' : 'Schedule'}</button>
                      {l.status === 'pending' && <button type="button" className="ghost small" onClick={() => setPayout({ loan: l, date: today(), cash })}>Pay out</button>}
                      {l.status === 'active' && <button type="button" className="ghost small" onClick={() => setRepay({ loan: l, amount: '', date: today(), cash, reference: '' })}>Repayment</button>}
                    </td>
                  </tr>
                  {open?.id === l.id && (
                    <tr><td colSpan={7}>
                      {!open.detail ? <p className="muted">Loading…</p> : (
                        <div className="table-wrap">
                          <table>
                            <thead><tr><th>#</th><th>Due</th><th className="num">Principal</th><th className="num">Interest</th><th className="num">Total</th><th className="num">Paid</th></tr></thead>
                            <tbody>
                              {open.detail.schedule.map((s) => {
                                const total = Number(s.principal_due) + Number(s.interest_due);
                                const paid = Number(s.principal_paid) + Number(s.interest_paid);
                                const late = paid < total && s.due_date < today();
                                return (
                                  <tr key={s.n}>
                                    <td>{s.n}</td><td>{formatDate(s.due_date)}{late && <span className="badge"> Overdue</span>}</td>
                                    <td className="num">{money(s.principal_due)}</td><td className="num">{money(s.interest_due)}</td>
                                    <td className="num">{money(total)}</td><td className="num">{paid >= total ? 'Paid' : paid > 0 ? money(paid) : '—'}</td>
                                  </tr>
                                );
                              })}
                            </tbody>
                          </table>
                          {open.detail.repayments.length > 0 && <p className="small"><strong>Repayments:</strong> {open.detail.repayments.map((r) => `${formatDate(r.paid_on)} ${money(r.amount)} (interest ${money(r.interest)}, principal ${money(r.principal)})`).join(' · ')}</p>}
                        </div>
                      )}
                    </td></tr>
                  )}
                </Fragment>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
