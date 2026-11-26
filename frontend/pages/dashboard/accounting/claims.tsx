import { FormEvent, useEffect, useState } from 'react';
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

// Insurance claims: notify, set a reserve (Claims Expense against Claims Reserve), approve or
// reject, then pay. Above the claim approval limit, the approver must be someone other than the
// person who recorded the claim. On payment the reinsurers' share is booked as recoverable.

export default function Claims() {
  return <AppShell><ClaimsApp /></AppShell>;
}

type Option = { id: string; name: string };
type Claim = { id: string; number: number; policy_id: string; policy: number; insured: string; loss_date: string; notified_on: string; description: string;
  claimed_amount: number | null; status: 'notified' | 'approved' | 'paid' | 'rejected'; reserve: number; approved_amount: number | null; paid_amount: number | null;
  paid_on: string | null; recovery: number; created_by: string; decision_note: string | null; sum_insured: number };
type Data = { claim_approval_limit: number; is_manager: boolean; me: string; claims: Claim[]; cash_accounts: Option[];
  policies: { id: string; number: number; insured: string; status: string; start_date: string; end_date: string }[];
  ledger: { claims_reserve: number; due_to_reinsurers: number; reinsurance_recoverable: number } };

const STATUS: Record<string, string> = { notified: 'Open', approved: 'Approved', paid: 'Paid', rejected: 'Rejected' };

function ClaimsApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [notify, setNotify] = useState<null | { policy_id: string; loss_date: string; notified_on: string; description: string; claimed_amount: string }>(null);
  const [reserve, setReserve] = useState<null | { claim: Claim; amount: string; note: string }>(null);
  const [decide, setDecide] = useState<null | { claim: Claim; approve: boolean; amount: string; note: string }>(null);
  const [pay, setPay] = useState<null | { claim: Claim; date: string; cash: string; reference: string }>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try { setData(await rpc<Data>('accounting', 'insurance_overview')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);
  const act = (fn: () => Promise<void>) => run(async () => { try { setError(''); await fn(); await load(); } catch (err: any) { setError(err.message); } });

  const saveNotify = (e: FormEvent) => { e.preventDefault(); act(async () => {
    await rpc('accounting', 'notify_claim', { p_data: notify }); toast.success('Claim recorded', { detail: 'Set a reserve for what you expect to pay' }); setNotify(null);
  }); };
  const saveReserve = async (e: FormEvent) => { e.preventDefault(); if (!reserve) return;
    if (!(await confirmDialog(`Set the reserve on claim ${reserve.claim.number} to ${money(Number(reserve.amount))}? The change posts to your books.`))) return;
    act(async () => { await rpc('accounting', 'set_claim_reserve', { p_claim: reserve.claim.id, p_reserve: Number(reserve.amount), p_note: reserve.note }); toast.success('Reserve set'); setReserve(null); });
  };
  const saveDecide = async (e: FormEvent) => { e.preventDefault(); if (!decide) return;
    if (!(await confirmDialog(decide.approve ? `Approve claim ${decide.claim.number} for ${money(Number(decide.amount))}?` : `Reject claim ${decide.claim.number}? Its reserve is released.`))) return;
    act(async () => {
      await rpc('accounting', 'decide_claim', { p_claim: decide.claim.id, p_approve: decide.approve, p_amount: decide.approve ? Number(decide.amount) : null, p_note: decide.note });
      toast.success(decide.approve ? 'Claim approved' : 'Claim rejected'); setDecide(null);
    });
  };
  const savePay = async (e: FormEvent) => { e.preventDefault(); if (!pay) return;
    if (!(await confirmDialog(`Pay ${money(pay.claim.approved_amount || 0)} to ${pay.claim.insured}? This posts to your books.`))) return;
    act(async () => {
      const r = await rpc<{ recoverable: number }>('accounting', 'pay_claim', { p_claim: pay.claim.id, p_date: pay.date, p_cash_account: pay.cash, p_reference: pay.reference });
      toast.success('Claim paid', Number(r.recoverable) > 0 ? { detail: `${money(r.recoverable)} recoverable from reinsurers` } : undefined); setPay(null);
    });
  };

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Claims didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={5} columns={6} />}</div>;
  const policies = data.policies;
  const openClaims = data.claims.filter((c) => c.status === 'notified' || c.status === 'approved');
  const cash = data.cash_accounts[0]?.id || '';
  const unreserved = data.claims.filter((c) => c.status === 'notified' && !Number(c.reserve));
  const toPay = data.claims.filter((c) => c.status === 'approved');

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Claims" line={`Claims on your policies. Approving more than ${money(data.claim_approval_limit)} needs someone other than the person who recorded the claim.`}>
        {policies.length > 0 && <button className="primary" onClick={() => setNotify({ policy_id: policies[0].id, loss_date: '', notified_on: today(), description: '', claimed_amount: '' })}>Record a claim</button>}
      </PageHead>
      {error && <ErrorNotice message={error} />}
      {(unreserved.length > 0 || toPay.length > 0) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {unreserved.length > 0 && <li>{unreserved.length} open claim{unreserved.length === 1 ? '' : 's'} with no reserve set</li>}
            {toPay.length > 0 && <li>{toPay.length} approved claim{toPay.length === 1 ? '' : 's'} waiting to be paid ({money(toPay.reduce((a, c) => a + Number(c.approved_amount || 0), 0))})</li>}
          </ul>
        </div>
      )}

      <div className="stats">
        <div className="card"><span className="muted small">Open claims</span><strong>{openClaims.length}</strong></div>
        <div className="card"><span className="muted small">Claims reserve</span><strong>{money(data.ledger.claims_reserve)}</strong></div>
        <div className="card"><span className="muted small">Recoverable from reinsurers</span><strong>{money(data.ledger.reinsurance_recoverable)}</strong></div>
      </div>

      {notify && (
        <form className="card" onSubmit={saveNotify}>
          <h2>Record a claim</h2>
          <div className="form-grid">
            <label>Policy<select required value={notify.policy_id} onChange={(e) => setNotify({ ...notify, policy_id: e.target.value })}>
              {policies.map((p) => <option key={p.id} value={p.id}>{p.number} · {p.insured}{p.status !== 'active' ? ' (cancelled)' : ''}</option>)}</select></label>
            <label>Date of loss<input required type="date" max={today()} value={notify.loss_date} onChange={(e) => setNotify({ ...notify, loss_date: e.target.value })} /></label>
            <label>Notified on<input required type="date" max={today()} value={notify.notified_on} onChange={(e) => setNotify({ ...notify, notified_on: e.target.value })} /></label>
            <label>Amount claimed<input type="number" min="0" step="0.01" value={notify.claimed_amount} onChange={(e) => setNotify({ ...notify, claimed_amount: e.target.value })} /></label>
            <label>What happened<textarea required maxLength={2000} value={notify.description} onChange={(e) => setNotify({ ...notify, description: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setNotify(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
        </form>
      )}

      {reserve && (
        <form className="card" onSubmit={saveReserve}>
          <h2>Reserve for claim {reserve.claim.number}</h2>
          <p className="muted">Now {money(reserve.claim.reserve)} · sum insured {money(reserve.claim.sum_insured)}</p>
          <div className="form-grid">
            <label>New reserve<input required type="number" min="0" step="0.01" max={Number(reserve.claim.sum_insured)} value={reserve.amount} onChange={(e) => setReserve({ ...reserve, amount: e.target.value })} /></label>
            <label>Note<input maxLength={300} value={reserve.note} onChange={(e) => setReserve({ ...reserve, note: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setReserve(null)}>Cancel</button><button className="primary" disabled={busy}>Set reserve</button></div>
        </form>
      )}

      {decide && (
        <form className="card" onSubmit={saveDecide}>
          <h2>{decide.approve ? 'Approve' : 'Reject'} claim {decide.claim.number}</h2>
          <div className="form-grid">
            {decide.approve && <label>Amount to pay<input required type="number" min="0.01" step="0.01" max={Number(decide.claim.sum_insured)} value={decide.amount} onChange={(e) => setDecide({ ...decide, amount: e.target.value })} /></label>}
            <label>Note<input maxLength={500} value={decide.note} onChange={(e) => setDecide({ ...decide, note: e.target.value })} /></label>
          </div>
          {decide.approve && Number(decide.amount) > Number(data.claim_approval_limit) && decide.claim.created_by === data.me &&
            <p className="error">You recorded this claim, so someone else must approve an amount above {money(data.claim_approval_limit)}.</p>}
          <div className="form-actions"><button type="button" onClick={() => setDecide(null)}>Cancel</button><button className="primary" disabled={busy}>{decide.approve ? 'Approve' : 'Reject'}</button></div>
        </form>
      )}

      {pay && (
        <form className="card" onSubmit={savePay}>
          <h2>Pay claim {pay.claim.number} to {pay.claim.insured}</h2>
          <div className="form-grid">
            <label>Date paid<input required type="date" max={today()} value={pay.date} onChange={(e) => setPay({ ...pay, date: e.target.value })} /></label>
            <label>From bank account<select required value={pay.cash} onChange={(e) => setPay({ ...pay, cash: e.target.value })}>
              {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></label>
            <label>Reference<input maxLength={120} value={pay.reference} onChange={(e) => setPay({ ...pay, reference: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setPay(null)}>Cancel</button><button className="primary" disabled={busy}>Pay {money(pay.claim.approved_amount || 0)}</button></div>
        </form>
      )}

      {data.claims.length === 0 ? (
        <EmptyState title={policies.length ? 'No claims yet' : 'Issue a policy first'} line="Claims are recorded against a policy on the Insurance page, then reserved, decided and paid here." />
      ) : (
        <div className="card table-wrap">
          <table className={k.collapse}>
            <thead><tr><th>Claim</th><th>Policyholder</th><th className={k.lo}>Loss</th><th className="num">Claimed</th><th className="num">Reserve</th><th className="num">Approved / paid</th><th></th></tr></thead>
            <tbody>{data.claims.map((c) => (
              <tr key={c.id} className={c.status === 'paid' || c.status === 'rejected' ? 'muted' : ''}>
                <td><strong>{c.number}</strong> <span className="badge">{STATUS[c.status]}</span><div className="muted small">Policy {c.policy} · {c.description.slice(0, 80)}</div></td>
                <td>{c.insured}</td>
                <td className={k.lo}>{formatDate(c.loss_date)}</td>
                <td className="num">{c.claimed_amount == null ? '—' : money(c.claimed_amount)}</td>
                <td className="num">{money(c.reserve)}</td>
                <td className="num">{c.status === 'paid' ? <>{money(c.paid_amount || 0)}<div className="muted small">{c.paid_on ? formatDate(c.paid_on) : ''}{Number(c.recovery) > 0 ? ` · ${money(c.recovery)} from reinsurers` : ''}</div></> : c.approved_amount != null ? money(c.approved_amount) : '—'}</td>
                <td className="num">{data.is_manager && <>
                  {(c.status === 'notified' || c.status === 'approved') && <button type="button" className="ghost small" onClick={() => setReserve({ claim: c, amount: String(c.reserve), note: '' })}>Reserve</button>}
                  {c.status === 'notified' && <button type="button" className="ghost small" onClick={() => setDecide({ claim: c, approve: true, amount: String(c.claimed_amount ?? c.reserve ?? ''), note: '' })}>Approve</button>}
                  {c.status === 'notified' && <button type="button" className="ghost small" onClick={() => setDecide({ claim: c, approve: false, amount: '', note: '' })}>Reject</button>}
                  {c.status === 'approved' && <button type="button" className="ghost small" onClick={() => setPay({ claim: c, date: today(), cash, reference: '' })}>Pay</button>}
                </>}</td>
              </tr>))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
