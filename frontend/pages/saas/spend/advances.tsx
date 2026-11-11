import { FormEvent, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import SpendNav from '@/components/SpendNav';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { Advance, useSpend } from '@/lib/spend';
import useSubmit from '@/lib/useSubmit';

export default function SpendAdvances() {
  return <AppShell><Advances /></AppShell>;
}

const STATUS: Record<string, string> = { open: 'Open', settled: 'Settled', void: 'Void' };

function Advances() {
  const { data, error, setError, load } = useSpend();
  const [issuing, setIssuing] = useState<null | { employee: string; amount: string; date: string; from: string; note: string }>(null);
  const [returning, setReturning] = useState<null | { advance: Advance; amount: string; date: string; to: string }>(null);
  const { busy, run } = useSubmit();

  const issue = (event: FormEvent) => {
    event.preventDefault();
    if (!issuing) return;
    return run(async () => {
      try {
        await rpc('spend', 'issue_advance', {
          p_employee: issuing.employee, p_amount: Number(issuing.amount), p_date: issuing.date, p_from: issuing.from, p_note: issuing.note
        });
        toast.success('Advance issued');
        setIssuing(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const giveBack = (event: FormEvent) => {
    event.preventDefault();
    if (!returning) return;
    return run(async () => {
      try {
        await rpc('spend', 'return_advance', {
          p_advance: returning.advance.id, p_amount: Number(returning.amount), p_date: returning.date, p_to: returning.to
        });
        toast.success('Return recorded');
        setReturning(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const voidIt = (a: Advance) => {
    if (!window.confirm(`Void the ${money(a.amount)} advance to ${a.person}? Its ledger entries are reversed.`)) return;
    return run(async () => {
      try {
        await rpc('spend', 'void_advance', { p_advance: a.id });
        toast.success('Advance voided');
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  if (!data) {
    return <div className="stack"><SpendNav />{error ? <div className="stack" role="alert"><p className="error">{error}</p><div><button type="button" onClick={() => load()}>Try again</button></div></div> : <SkeletonTable rows={4} columns={5} />}</div>;
  }

  const outstanding = data.advances.reduce((sum, a) => sum + Number(a.outstanding), 0);
  const firstCash = data.cash_accounts[0]?.id || '';

  return (
    <div className="stack">
      <SpendNav />
      <div className="page-head">
        <div>
          <h1>Employee advances</h1>
          <p className="muted">Cash given to staff ahead of spending. It sits in Employee Advances until it's returned. Outstanding: {money(outstanding)}</p>
        </div>
        <button className="primary" disabled={data.employees.length === 0} onClick={() => setIssuing({ employee: data.employees[0]?.id || '', amount: '', date: today(), from: firstCash, note: '' })}>Issue advance</button>
      </div>

      {error && <p className="error">{error}</p>}

      {issuing && (
        <form className="card" onSubmit={issue}>
          <h2>Issue an advance</h2>
          <div className="form-grid">
            <label>Employee
              <select required value={issuing.employee} onChange={(e) => setIssuing({ ...issuing, employee: e.target.value })}>
                {data.employees.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}
              </select>
            </label>
            <label>Amount<input required type="number" min="0.01" step="0.01" value={issuing.amount} onChange={(e) => setIssuing({ ...issuing, amount: e.target.value })} /></label>
            <label>Date<input required type="date" max={today()} value={issuing.date} onChange={(e) => setIssuing({ ...issuing, date: e.target.value })} /></label>
            <label>Paid from
              <select required value={issuing.from} onChange={(e) => setIssuing({ ...issuing, from: e.target.value })}>
                <option value="">Choose an account</option>
                {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
              </select>
            </label>
            <label>Note<input maxLength={300} placeholder="Trip float" value={issuing.note} onChange={(e) => setIssuing({ ...issuing, note: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" onClick={() => setIssuing(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Issue advance</button>
          </div>
        </form>
      )}

      {returning && (
        <form className="card" onSubmit={giveBack}>
          <h2>Money returned by {returning.advance.person}</h2>
          <p className="muted">Still outstanding: {money(returning.advance.outstanding)}</p>
          <div className="form-grid">
            <label>Amount<input required type="number" min="0.01" max={returning.advance.outstanding} step="0.01" value={returning.amount} onChange={(e) => setReturning({ ...returning, amount: e.target.value })} /></label>
            <label>Date<input required type="date" min={returning.advance.issued_on} max={today()} value={returning.date} onChange={(e) => setReturning({ ...returning, date: e.target.value })} /></label>
            <label>Paid into
              <select required value={returning.to} onChange={(e) => setReturning({ ...returning, to: e.target.value })}>
                <option value="">Choose an account</option>
                {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
              </select>
            </label>
          </div>
          <div className="form-actions">
            <button type="button" onClick={() => setReturning(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Record return</button>
          </div>
        </form>
      )}

      <div className="card table-wrap">
        {data.advances.length === 0 ? (
          <EmptyState compact icon="money" title="No advances yet" line="Issue one when staff need cash before a trip or purchase." />
        ) : (
          <table>
            <thead><tr><th>Date</th><th>Employee</th><th>Note</th><th className="num">Amount</th><th className="num">Outstanding</th><th>Status</th><th /></tr></thead>
            <tbody>
              {data.advances.map((a) => (
                <tr key={a.id}>
                  <td>{formatDate(a.issued_on)}</td>
                  <td>{a.person}</td>
                  <td className="muted">{a.note || '—'}</td>
                  <td className="num">{money(a.amount)}</td>
                  <td className="num">{money(a.outstanding)}</td>
                  <td>{STATUS[a.status] || a.status}</td>
                  <td className="num">
                    {a.status === 'open' && (
                      <button type="button" className="ghost small" onClick={() => setReturning({ advance: a, amount: String(a.outstanding), date: today(), to: firstCash })}>Record return</button>
                    )}
                    {a.status !== 'void' && <button type="button" className="ghost small" disabled={busy} onClick={() => voidIt(a)}>Void</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
