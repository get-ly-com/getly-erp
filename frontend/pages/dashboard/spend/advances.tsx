import { FormEvent, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Drawer from '@/components/Drawer';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import SpendNav from '@/components/SpendNav';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { Advance, useSpend } from '@/lib/spend';
import useSubmit from '@/lib/useSubmit';
import k from '@/styles/spend.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function SpendAdvances() {
  return <AppShell><Advances /></AppShell>;
}

const STATUS: Record<string, string> = { open: 'Open', settled: 'Settled', void: 'Void' };
const BADGE: Record<string, string> = { open: 'pending', settled: 'paid', void: 'void' };

function Advances() {
  const { data, error, setError, load } = useSpend();
  const [issuing, setIssuing] = useState<null | { employee: string; amount: string; date: string; from: string; note: string }>(null);
  const [returning, setReturning] = useState<null | { advance: Advance; amount: string; date: string; to: string }>(null);
  const { busy, run } = useSubmit();
  const [viewId, setViewId] = useState<string | null>(null);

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

  const voidIt = async (a: Advance) => {
    if (!(await confirmDialog(`Void the ${money(a.amount)} advance to ${a.person}? Its ledger entries are reversed.`))) return;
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
    return <div className="stack"><SpendNav />{error ? <ErrorNotice title="Could not load spend" message={error} onRetry={() => load()} /> : <><SkeletonStats count={3} /><SkeletonTable rows={4} columns={7} /></>}</div>;
  }

  const outstanding = data.advances.reduce((sum, a) => sum + Number(a.outstanding), 0);
  const firstCash = data.cash_accounts[0]?.id || '';
  const viewed = data.advances.find((a) => a.id === viewId) || null;

  return (
    <div className="stack">
      <SpendNav />
      <div className="page-head">
        <div>
          <h1>Employee advances</h1>
          <p className="muted">Cash given to staff ahead of spending. It sits in Employee Advances until it's returned.</p>
        </div>
        <button className="primary" disabled={data.employees.length === 0} onClick={() => setIssuing({ employee: data.employees[0]?.id || '', amount: '', date: today(), from: firstCash, note: '' })}>Issue advance</button>
      </div>

      <ErrorNotice message={error} />

      {data.advances.length > 0 && (
        <div className="stats">
          <div className="card"><span className="stat-label">Outstanding</span><span className="stat-value">{money(outstanding)}</span></div>
          <div className="card"><span className="stat-label">Open advances</span><span className="stat-value">{data.advances.filter((a) => a.status === 'open').length}</span></div>
          <div className="card"><span className="stat-label">People holding cash</span><span className="stat-value">{new Set(data.advances.filter((a) => a.status === 'open').map((a) => a.person)).size}</span></div>
        </div>
      )}

      {(() => {
        const cutoff = new Date(Date.now() - 30 * 864e5).toISOString().slice(0, 10);
        const stale = data.advances.filter((a) => a.status === 'open' && a.issued_on < cutoff);
        return stale.length > 0 && (
          <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
            <strong>Needs attention</strong>
            <ul><li><b>{stale.length}</b> {stale.length === 1 ? 'advance has' : 'advances have'} been open over 30 days ({money(stale.reduce((s, a) => s + Number(a.outstanding), 0))} with {Array.from(new Set(stale.map((a) => a.person))).join(', ')}). Ask for receipts or the cash back.</li></ul>
          </div>
        );
      })()}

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
          <EmptyState compact icon="money" title="No advances yet" line="Issue one when staff need cash before a trip or purchase." action={data.employees.length ? { label: 'Issue advance', onClick: () => setIssuing({ employee: data.employees[0]?.id || '', amount: '', date: today(), from: firstCash, note: '' }) } : undefined} />
        ) : (
          <table className={k.collapse}>
            <thead><tr><th>Date</th><th>Employee</th><th className={k.lo}>Note</th><th className="num">Amount</th><th className="num">Outstanding</th><th>Status</th><th /></tr></thead>
            <tbody>
              {data.advances.map((a) => (
                <tr key={a.id}>
                  <td>{formatDate(a.issued_on)}</td>
                  <td><button type="button" className="link" onClick={() => setViewId(a.id)} aria-label={`Open advance to ${a.person}`}>{a.person}</button></td>
                  <td className={`muted wrap ${k.lo}`}>{a.note || '—'}</td>
                  <td className="num">{money(a.amount)}</td>
                  <td className="num">{money(a.outstanding)}</td>
                  <td><span className={`badge ${BADGE[a.status] || ''}`}>{STATUS[a.status] || a.status}</span></td>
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

      <Drawer open={!!viewed} title={viewed ? `Advance to ${viewed.person}` : ''} subtitle={viewed ? formatDate(viewed.issued_on) : undefined} onClose={() => setViewId(null)}
        footer={viewed && viewed.status === 'open' && <button type="button" className="primary" onClick={() => { setReturning({ advance: viewed, amount: String(viewed.outstanding), date: today(), to: firstCash }); setViewId(null); }}>Record return</button>}>
        {viewed && (
          <dl className="stack">
            <div><dt className="stat-label">Outstanding</dt><dd className="stat-value">{money(viewed.outstanding)}</dd></div>
            <div><dt className="stat-label">Issued</dt><dd>{money(viewed.amount)}</dd></div>
            <div><dt className="stat-label">Returned so far</dt><dd>{money(Number(viewed.amount) - Number(viewed.outstanding))}</dd></div>
            <div><dt className="stat-label">Status</dt><dd><span className={`badge ${BADGE[viewed.status] || ''}`}>{STATUS[viewed.status] || viewed.status}</span></dd></div>
            <div><dt className="stat-label">Note</dt><dd>{viewed.note || 'No note'}</dd></div>
          </dl>
        )}
      </Drawer>
    </div>
  );
}
