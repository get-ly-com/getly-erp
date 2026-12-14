import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AccountingNav from '@/components/AccountingNav';
import { PageHead, StatusPill } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import DocumentEmail from '@/components/DocumentEmail';
import { dupWhy, useDupFlags } from '@/components/DuplicatePayStopper';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import Segmented from '@/components/ui/Segmented';
import kit from '@/styles/accounting.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function PaymentRuns() {
  return <AppShell><PaymentRunsApp /></AppShell>;
}

type Bank = { bank_name: string | null; account_name: string | null; account_number: string | null; routing_code: string | null; iban: string | null; swift: string | null };
type RunLine = Bank & { bill_id: string; bill_number: string; vendor: string; vendor_ref: string | null; gross: number; discount: number; cash: number; paid: boolean };
type Run = { id: string; run_number: string; pay_date: string; due_by: string; bank: string; status: string; note: string | null;
  total_gross: number; total_discount: number; total_cash: number; created_by: string | null; approved_by: string | null; paid_at: string | null; lines: RunLine[] };
type Vendor = Bank & { id: string; name: string; discount_pct: number; discount_days: number };
type Data = { runs: Run[]; bank_accounts: { id: string; name: string }[]; vendors: Vendor[]; is_manager: boolean };
type Candidate = { bill_id: string; bill_number: string; vendor: string; bill_date: string; due_date: string; balance: number;
  discount_pct: number; discount_until: string; discount: number; approval: string; payable: boolean; currency: string };

const plusDays = (days: number) => {
  const d = new Date();
  d.setDate(d.getDate() + days);
  return d.toISOString().slice(0, 10);
};

function PaymentRunsApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [plan, setPlan] = useState<null | { pay: string; due: string; bank: string; note: string; candidates: Candidate[] | null; picked: Set<string> }>(null);
  const [terms, setTerms] = useState<null | (Vendor & { pct: string; days: string })>(null);
  const [open, setOpen] = useState<string | null>(null);
  const [runShow, setRunShow] = useState<'all' | 'draft' | 'approved' | 'paid' | 'cancelled'>('all');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc<Data>('accounting', 'ap_runs_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const act = (fn: () => Promise<unknown>, done: string) => run(async () => {
    try {
      await fn();
      toast.success(done);
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const findBills = () => plan && run(async () => {
    try {
      const candidates = await rpc<Candidate[]>('accounting', 'ap_run_candidates', { p_due_by: plan.due, p_pay_date: plan.pay });
      setPlan({ ...plan, candidates, picked: new Set(candidates.filter((c) => c.payable).map((c) => c.bill_id)) });
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  });

  const createRun = () => {
    if (!plan) return;
    return act(async () => {
      await rpc('accounting', 'ap_create_run', { p_pay_date: plan.pay, p_due_by: plan.due, p_bank: plan.bank, p_bills: Array.from(plan.picked), p_note: plan.note });
      setPlan(null);
    }, 'Payment run created as a draft');
  };

  const saveTerms = (event: FormEvent) => {
    event.preventDefault();
    if (!terms) return;
    return act(async () => {
      await rpc('accounting', 'ap_save_vendor_terms', { p_vendor: terms.id, p_data: {
        discount_pct: terms.pct, discount_days: terms.days, bank_name: terms.bank_name, account_name: terms.account_name,
        account_number: terms.account_number, routing_code: terms.routing_code, iban: terms.iban, swift: terms.swift } });
      setTerms(null);
    }, `Terms saved for ${terms.name}`);
  };

  const dupFlags = useDupFlags(plan?.candidates?.map((c) => c.bill_id) ?? []);

  const exportFile = (r: Run) => downloadCsv(`${r.run_number}-bank-file.csv`, [
    ['Payment date', 'Vendor', 'Account name', 'Bank', 'Account number', 'Sort / routing code', 'IBAN', 'SWIFT / BIC', 'Amount', 'Reference'],
    ...r.lines.map((l) => [r.pay_date, l.vendor, l.account_name || l.vendor, l.bank_name, l.account_number, l.routing_code, l.iban, l.swift,
      Number(l.cash).toFixed(2), [r.run_number, l.vendor_ref || l.bill_number].join(' ')])
  ]);

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Payment runs didn’t load" message={error} onRetry={() => { load(); }} /> : <SkeletonTable rows={4} columns={6} />}</div>;
  }

  const nRuns = (st: string) => data.runs.filter((r) => st === 'all' || r.status === st).length;
  const runs = data.runs.filter((r) => runShow === 'all' || r.status === runShow);
  const drafts = nRuns('draft');
  const approved = nRuns('approved');
  const noBank = data.vendors.filter((v) => ![v.bank_name, v.account_number, v.iban].some(Boolean)).length;
  const picked = plan?.candidates?.filter((c) => plan.picked.has(c.bill_id)) || [];
  const setField = (k: keyof Bank, v: string) => terms && setTerms({ ...terms, [k]: v });

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Payment runs" line="Pay many approved bills at once. Early-payment discounts are taken automatically and booked to Purchase Discounts Received. Approve a run, export the bank file, then mark it paid to post the payments.">
        {data.is_manager && (
          <button className="primary" onClick={() => setPlan({ pay: today(), due: plusDays(14), bank: data.bank_accounts[0]?.id || '', note: '', candidates: null, picked: new Set() })}>New payment run</button>
        )}
      </PageHead>

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      {(drafts > 0 || approved > 0 || noBank > 0) && (
        <div className={`card ${kit.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {drafts > 0 && <li><b>{drafts}</b> draft {drafts === 1 ? 'run is' : 'runs are'} waiting for approval. <button type="button" className="link" onClick={() => setRunShow('draft')}>Show drafts</button></li>}
            {approved > 0 && <li><b>{approved}</b> approved {approved === 1 ? 'run has' : 'runs have'} not been marked paid yet. <button type="button" className="link" onClick={() => setRunShow('approved')}>Show approved</button></li>}
            {noBank > 0 && <li><b>{noBank}</b> {noBank === 1 ? 'vendor has' : 'vendors have'} no bank details, so their lines in the bank file will be blank.</li>}
          </ul>
        </div>
      )}

      {plan && (
        <div className="card">
          <h2>New payment run</h2>
          <div className="form-grid">
            <label>Pay on<input type="date" value={plan.pay} onChange={(e) => setPlan({ ...plan, pay: e.target.value, candidates: null })} /></label>
            <label>Bills due by<input type="date" value={plan.due} onChange={(e) => setPlan({ ...plan, due: e.target.value, candidates: null })} /></label>
            <label>Pay from
              <select value={plan.bank} onChange={(e) => setPlan({ ...plan, bank: e.target.value })}>
                {data.bank_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
              </select>
            </label>
            <label>Note<input maxLength={200} value={plan.note} onChange={(e) => setPlan({ ...plan, note: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" onClick={() => setPlan(null)}>Cancel</button>
            <button className="primary" disabled={busy} onClick={findBills}>Find bills</button>
          </div>
          {plan.candidates && (plan.candidates.length === 0 ? <p className="muted">No open bills are due by that date.</p> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th /><th>Bill</th><th>Vendor</th><th>Due</th><th className="num">Owed</th><th className="num">Discount</th><th className="num">To pay</th><th>Status</th></tr></thead>
                <tbody>{plan.candidates.map((c) => (
                  <tr key={c.bill_id} className={c.payable ? '' : 'muted'}>
                    <td><input type="checkbox" disabled={!c.payable} checked={plan.picked.has(c.bill_id)} onChange={(e) => {
                      const next = new Set(plan.picked);
                      if (e.target.checked) next.add(c.bill_id); else next.delete(c.bill_id);
                      setPlan({ ...plan, picked: next });
                    }} /></td>
                    <td>{c.bill_number}</td>
                    <td>{c.vendor}</td>
                    <td>{formatDate(c.due_date)}</td>
                    <td className="num">{money(c.balance)}</td>
                    <td className="num">{Number(c.discount) > 0 ? <>{money(c.discount)}<div className="muted">{Number(c.discount_pct)}% until {formatDate(c.discount_until)}</div></> : '—'}</td>
                    <td className="num">{money(Number(c.balance) - Number(c.discount))}</td>
                    <td>{!c.payable ? (c.approval !== 'approved' && c.approval !== 'not_needed' ? `Approval ${c.approval}` : `${c.currency} bill, pay it from Bills`) : c.approval === 'approved' ? 'Approved' : 'Ready'}
                      {dupFlags[c.bill_id] && <div className="small text-danger" title={dupWhy(dupFlags[c.bill_id].reasons)}>Possible duplicate: <Link href={`/dashboard/accounting/bills?open=${dupFlags[c.bill_id].other_id}`}>see the other bill</Link></div>}
                    </td>
                  </tr>
                ))}</tbody>
              </table>
              <p>{picked.length} bills · owed {money(picked.reduce((s, c) => s + Number(c.balance), 0))} · discounts {money(picked.reduce((s, c) => s + Number(c.discount), 0))} ·
                to pay <strong>{money(picked.reduce((s, c) => s + Number(c.balance) - Number(c.discount), 0))}</strong></p>
              <div className="form-actions"><button className="primary" disabled={busy || picked.length === 0 || !plan.bank} onClick={createRun}>Create draft run</button></div>
            </div>
          ))}
        </div>
      )}

      <div className="card table-wrap" aria-live="polite">
        <h2>Runs</h2>
        {data.runs.length > 0 && (
          <div className={kit.listBar}>
            <Segmented label="Show runs" size="sm" value={runShow} onChange={setRunShow} options={[
              { value: 'all', label: `All ${nRuns('all')}` }, { value: 'draft', label: `Draft ${drafts}` }, { value: 'approved', label: `Approved ${approved}` },
              { value: 'paid', label: `Paid ${nRuns('paid')}` }, { value: 'cancelled', label: `Cancelled ${nRuns('cancelled')}` }]} />
          </div>
        )}
        {data.runs.length === 0 ? (
          <EmptyState compact icon="money" title="No payment runs yet" line="Create a run to pay a batch of approved bills." />
        ) : runs.length === 0 ? (
          <EmptyState compact icon="search" title={`No ${runShow} runs`} line="Pick another status." action={{ label: 'Clear filters', onClick: () => setRunShow('all') }} />
        ) : (
          <table className={kit.collapse}>
            <thead><tr><th>Run</th><th>Pay on</th><th className={kit.lo}>From</th><th className="num">Bills</th><th className={`num ${kit.lo}`}>Discount</th><th className="num">Paid out</th><th>Status</th><th /></tr></thead>
            <tbody>{runs.map((r) => [
              <tr key={r.id}>
                <td><button className="ghost small" aria-expanded={open === r.id} onClick={() => setOpen(open === r.id ? null : r.id)}>{r.run_number}</button>
                  {r.note && <div className="muted">{r.note}</div>}</td>
                <td>{formatDate(r.pay_date)}</td>
                <td className={kit.lo}>{r.bank}</td>
                <td className="num">{r.lines.length}</td>
                <td className={`num ${kit.lo}`}>{money(r.total_discount)}</td>
                <td className="num">{money(r.total_cash)}</td>
                <td><StatusPill status={r.status === 'paid' ? 'paid' : r.status === 'cancelled' ? 'void' : r.status === 'approved' ? 'open' : 'draft'} label={r.status.charAt(0).toUpperCase() + r.status.slice(1)} />
                  {r.approved_by && <div className="muted">Approved by {r.approved_by}</div>}</td>
                <td className="num">
                  <button className="ghost small" onClick={() => exportFile(r)}>Bank file</button>
                  {data.is_manager && r.status === 'paid' && <DocumentEmail kind="remittance" refId={r.id} label="Email remittance" className="ghost small" />}
                  {data.is_manager && r.status === 'draft' && <button className="ghost small" disabled={busy} onClick={() => act(() => rpc('accounting', 'ap_set_run_status', { p_run: r.id, p_status: 'approved' }), `${r.run_number} approved`)}>Approve</button>}
                  {data.is_manager && r.status === 'approved' && (
                    <>
                      <button className="ghost small" disabled={busy} onClick={async () => (await confirmDialog(`Post ${r.lines.length} payments totalling ${money(r.total_cash)} on ${formatDate(r.pay_date)}?`)) &&
                        act(() => rpc('accounting', 'ap_pay_run', { p_run: r.id }), `${r.run_number} paid and posted. Use Email remittance to tell your suppliers.`)}>Mark paid</button>
                      <button className="ghost small" disabled={busy} onClick={() => act(() => rpc('accounting', 'ap_set_run_status', { p_run: r.id, p_status: 'draft' }), 'Back to draft')}>Unapprove</button>
                    </>
                  )}
                  {data.is_manager && (r.status === 'draft' || r.status === 'approved') && (
                    <button className="ghost small" disabled={busy} onClick={async () => (await confirmDialog(`Cancel ${r.run_number}? Nothing has been posted.`)) &&
                      act(() => rpc('accounting', 'ap_set_run_status', { p_run: r.id, p_status: 'cancelled' }), `${r.run_number} cancelled`)}>Cancel</button>
                  )}
                </td>
              </tr>,
              open === r.id && (
                <tr key={`${r.id}-lines`}><td colSpan={8}>
                  <table>
                    <thead><tr><th>Bill</th><th>Vendor</th><th>Bank details</th><th className="num">Owed</th><th className="num">Discount</th><th className="num">Paid</th></tr></thead>
                    <tbody>{r.lines.map((l) => (
                      <tr key={l.bill_id}>
                        <td>{l.bill_number}</td>
                        <td>{l.vendor}</td>
                        <td className="muted">{[l.bank_name, l.account_number, l.routing_code, l.iban, l.swift].filter(Boolean).join(' · ') || 'No bank details'}</td>
                        <td className="num">{money(l.gross)}</td>
                        <td className="num">{money(l.discount)}</td>
                        <td className="num">{money(l.cash)}</td>
                      </tr>
                    ))}</tbody>
                  </table>
                </td></tr>
              )
            ])}</tbody>
          </table>
        )}
      </div>

      {terms && (
        <form className="card" onSubmit={saveTerms}>
          <h2>Payment terms: {terms.name}</h2>
          <div className="form-grid">
            <label>Early-payment discount %<input type="number" min="0" max="99" step="0.01" value={terms.pct} onChange={(e) => setTerms({ ...terms, pct: e.target.value })} /></label>
            <label>If paid within (days of the bill date)<input type="number" min="0" step="1" value={terms.days} onChange={(e) => setTerms({ ...terms, days: e.target.value })} /></label>
            <label>Bank<input value={terms.bank_name || ''} onChange={(e) => setField('bank_name', e.target.value)} /></label>
            <label>Account name<input value={terms.account_name || ''} onChange={(e) => setField('account_name', e.target.value)} /></label>
            <label>Account number<input value={terms.account_number || ''} onChange={(e) => setField('account_number', e.target.value)} /></label>
            <label>Sort / routing code<input value={terms.routing_code || ''} onChange={(e) => setField('routing_code', e.target.value)} /></label>
            <label>IBAN<input value={terms.iban || ''} onChange={(e) => setField('iban', e.target.value)} /></label>
            <label>SWIFT / BIC<input value={terms.swift || ''} onChange={(e) => setField('swift', e.target.value)} /></label>
          </div>
          <p className="muted">Example: 2% within 10 days means a bill of 1,000 paid within 10 days of its date costs 980.</p>
          <div className="form-actions">
            <button type="button" onClick={() => setTerms(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Save</button>
          </div>
        </form>
      )}

      <div className="card table-wrap">
        <h2>Vendor discounts and bank details</h2>
        <table>
          <thead><tr><th>Vendor</th><th>Discount</th><th>Bank details</th><th /></tr></thead>
          <tbody>{data.vendors.map((v) => (
            <tr key={v.id}>
              <td>{v.name}</td>
              <td>{Number(v.discount_pct) > 0 ? `${Number(v.discount_pct)}% within ${v.discount_days} days` : '—'}</td>
              <td className="muted">{[v.bank_name, v.account_number, v.routing_code, v.iban, v.swift].filter(Boolean).join(' · ') || '—'}</td>
              <td className="num">{data.is_manager && <button className="ghost small" aria-label={`Edit ${v.name}`} onClick={() => setTerms({ ...v, pct: String(v.discount_pct), days: String(v.discount_days) })}>Edit</button>}</td>
            </tr>
          ))}</tbody>
        </table>
      </div>
    </div>
  );
}
