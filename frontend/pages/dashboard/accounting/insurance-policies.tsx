import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { Amount, PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import k from '@/styles/accounting.module.css';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Policy administration after bind: endorsements (mid-term changes with pro-rata premium) and renewals.
// Quotes are bound on Rating and quotes; new policies are issued on Insurance.
export default function InsurancePolicies() {
  return <AppShell><PoliciesApp /></AppShell>;
}

const RENEWAL: Record<string, string> = { invited: 'Invited to renew', renewed: 'Renewed', lapsed: 'Lapsed' };

function PoliciesApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [show, setShow] = useState<'renewals' | 'active' | 'all'>('renewals');
  const [endorse, setEndorse] = useState<any>(null);
  const [renew, setRenew] = useState<any>(null);
  const [open, setOpen] = useState<any>(null);
  const { busy, run } = useSubmit();
  const load = () => rpc('accounting', 'ins_admin_overview').then((d: any) => { setData(d); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  const policies: any[] = data?.policies || [];
  const due = policies.filter((p) => p.status === 'active' && p.renewal_status !== 'renewed' && p.renewal_status !== 'lapsed' && p.days_left <= 60);
  const shown = show === 'renewals' ? due : show === 'active' ? policies.filter((p) => p.status === 'active') : policies;

  const mark = async (p: any, action: 'invite' | 'lapse') => {
    if (action === 'lapse' && !(await confirmDialog(`Mark policy ${p.number} as lapsed? It will not be renewed.`))) return;
    run(async () => {
      try { await rpc('accounting', 'ins_policy_renew', { p_policy: p.id, p_data: { action } }); toast.success(action === 'invite' ? 'Marked as invited to renew' : 'Marked as lapsed'); await load(); }
      catch (err: any) { toast.error(err.message); }
    });
  };
  const saveEndorse = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const r: any = await rpc('accounting', 'ins_policy_endorse', { p_policy: endorse.policy.id, p_data: endorse });
        const adj = Number(r.adjustment);
        toast.success(`Endorsement ${r.number} added`, { detail: adj > 0 ? `${money(adj)} additional premium added as a new instalment.` : adj < 0 ? `${money(-adj)} return premium taken off instalments not yet invoiced.` : 'No premium change.' });
        setEndorse(null); await load();
      } catch (err: any) { toast.error('Could not endorse the policy', { detail: err.message }); }
    });
  };
  const saveRenew = async (e: FormEvent) => {
    e.preventDefault();
    if (!(await confirmDialog(`Renew policy ${renew.policy.number} from ${formatDate(renew.policy.end_date)} for ${money(Number(renew.premium))}? A new policy is issued and its instalments scheduled.`))) return;
    run(async () => {
      try { await rpc('accounting', 'ins_policy_renew', { p_policy: renew.policy.id, p_data: renew }); toast.success('Policy renewed'); setRenew(null); await load(); }
      catch (err: any) { toast.error('Could not renew', { detail: err.message }); }
    });
  };

  // pro-rata preview for the endorsement form
  const preview = (() => {
    if (!endorse?.effective_on || !endorse?.premium) return null;
    const p = endorse.policy;
    const days = (Date.parse(p.end_date) - Date.parse(p.start_date)) / 864e5 + 1;
    const left = (Date.parse(p.end_date) - Date.parse(endorse.effective_on)) / 864e5 + 1;
    if (left <= 0 || left > days) return null;
    return Math.round((Number(endorse.premium) - Number(p.premium)) * left / days * 100) / 100;
  })();

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Policy changes and renewals" line={<>Change cover mid-term with a fair pro-rata premium, and renew policies before they run out. Quotes are bound on <Link href="/dashboard/accounting/insurance-quotes">Rating and quotes</Link>.</>} />
      {error && <ErrorNotice title="Policies didn’t load" message={error} onRetry={load} />}
      {!data ? (error ? null : <SkeletonTable rows={4} columns={6} />) : policies.length === 0 ? (
        <div className="card"><EmptyState icon="docs" title="No policies yet" line="Bind a quote or issue a policy first. Its changes and renewal show here." action={{ label: 'Open Insurance', href: '/dashboard/accounting/insurance' }} /></div>
      ) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted small">Renewals due in 60 days</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{due.length}</strong><span className="muted small"><Amount value={due.reduce((n, p) => n + Number(p.premium), 0)} /> premium</span></div>
            <div className="card"><span className="muted small">Endorsements this year</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{policies.reduce((n, p) => n + p.endorsements.filter((e: any) => e.effective_on >= `${new Date().getFullYear()}-01-01`).length, 0)}</strong></div>
          </div>
          <Segmented label="Show policies" size="sm" value={show} onChange={setShow} options={[{ value: 'renewals', label: `Renewals due ${due.length}` }, { value: 'active', label: 'Active' }, { value: 'all', label: 'All' }]} />
          {shown.length === 0 ? <div className="card"><EmptyState compact tone="done" icon="check" title="Nothing due to renew" line="Policies show here 60 days before they end." /></div> : (
            <div className="card table-wrap">
              <table className={k.collapse}>
                <thead><tr><th>Policy</th><th>Insured</th><th className={k.lo}>Cover</th><th>Sum insured</th><th>Premium</th><th>Renewal</th><th /></tr></thead>
                <tbody>{shown.map((p) => (
                  <tr key={p.id} className={p.status === 'cancelled' ? 'muted' : ''}>
                    <td><button className="link" onClick={() => setOpen(p)}><strong>#{p.number}</strong></button> <span className="muted small">{p.product}</span>{p.renewed_from_number && <div className="muted small">Renews #{p.renewed_from_number}</div>}{p.endorsements.length > 0 && <div className="muted small">{p.endorsements.length} endorsement{p.endorsements.length > 1 ? 's' : ''}</div>}</td>
                    <td>{p.insured || '—'}</td>
                    <td className={k.lo}>{formatDate(p.start_date)} to {formatDate(p.end_date)}{p.status === 'active' && p.days_left >= 0 && p.days_left <= 60 && <div><span className="badge warn">{p.days_left} days left</span></div>}{p.status === 'cancelled' && <span className="badge">Cancelled</span>}</td>
                    <td><Amount value={p.sum_insured} /></td><td><Amount value={p.premium} /></td>
                    <td>{p.renewal_status ? <span className="badge">{RENEWAL[p.renewal_status]}{p.renewed_to_number ? ` as #${p.renewed_to_number}` : ''}</span> : '—'}</td>
                    <td className="no-print">{p.status === 'active' && <>
                      <button className="ghost small" onClick={() => setEndorse({ policy: p, effective_on: today() > p.end_date ? p.end_date : today() < p.start_date ? p.start_date : today(), sum_insured: p.sum_insured, premium: p.premium, reason: '', details: '' })}>Endorse</button>
                      {p.renewal_status !== 'renewed' && p.renewal_status !== 'lapsed' && <>
                        {!p.renewal_status && <button className="ghost small" disabled={busy} onClick={() => mark(p, 'invite')}>Invited</button>}
                        <button className="ghost small" onClick={() => setRenew({ policy: p, premium: p.premium, sum_insured: p.sum_insured, instalments: '1', notes: '' })}>Renew</button>
                        <button className="ghost small" disabled={busy} onClick={() => mark(p, 'lapse')}>Lapse</button></>}
                    </>}</td>
                  </tr>
                ))}</tbody>
              </table>
            </div>
          )}
        </>
      )}

      {endorse && (
        <Modal title={`Endorse policy #${endorse.policy.number}`} onClose={() => setEndorse(null)}>
          <form className="stack" onSubmit={saveEndorse}>
            <label>What is changing<input required autoFocus value={endorse.reason} onChange={(e) => setEndorse({ ...endorse, reason: e.target.value })} placeholder="Two vans added to the fleet" maxLength={200} /></label>
            <label>Takes effect<input type="date" required min={endorse.policy.start_date} max={endorse.policy.end_date} value={endorse.effective_on} onChange={(e) => setEndorse({ ...endorse, effective_on: e.target.value })} /></label>
            <div className="form-grid">
              <label>New sum insured<input type="number" min="0.01" step="0.01" value={endorse.sum_insured} onChange={(e) => setEndorse({ ...endorse, sum_insured: e.target.value })} /></label>
              <label>New full-term premium<input type="number" min="0.01" step="0.01" value={endorse.premium} onChange={(e) => setEndorse({ ...endorse, premium: e.target.value })} /></label>
            </div>
            <label>Details<textarea value={endorse.details} onChange={(e) => setEndorse({ ...endorse, details: e.target.value })} placeholder="Vehicles, drivers, locations or clauses added or removed" /></label>
            {preview !== null && <p className="muted">{preview > 0 ? <>Additional premium <strong>{money(preview)}</strong>, billed as a new instalment.</> : preview < 0 ? <>Return premium <strong>{money(-preview)}</strong>, taken off instalments not yet invoiced.</> : 'No premium change.'}</p>}
            <div className="actions"><button type="button" onClick={() => setEndorse(null)}>Cancel</button><button className="primary" disabled={busy}>Add endorsement</button></div>
          </form>
        </Modal>
      )}
      {renew && (
        <Modal title={`Renew policy #${renew.policy.number}`} onClose={() => setRenew(null)}>
          <form className="stack" onSubmit={saveRenew}>
            <p className="muted">New cover starts {formatDate(new Date(Date.parse(renew.policy.end_date) + 864e5).toISOString().slice(0, 10))} for {renew.policy.term_months} months on {renew.policy.product}.</p>
            <div className="form-grid">
              <label>Renewal premium<input type="number" required min="0.01" step="0.01" value={renew.premium} onChange={(e) => setRenew({ ...renew, premium: e.target.value })} /></label>
              <label>Sum insured<input type="number" required min="0.01" step="0.01" value={renew.sum_insured} onChange={(e) => setRenew({ ...renew, sum_insured: e.target.value })} /></label>
            </div>
            {Number(renew.policy.premium) > 0 && <p className="muted small">{Number(renew.premium) >= Number(renew.policy.premium) ? 'Up' : 'Down'} {Math.abs(Math.round((Number(renew.premium) / Number(renew.policy.premium) - 1) * 1000) / 10)}% on this year.</p>}
            <label>Instalments<input type="number" min="1" max="24" value={renew.instalments} onChange={(e) => setRenew({ ...renew, instalments: e.target.value })} /></label>
            <label>Notes<textarea value={renew.notes} onChange={(e) => setRenew({ ...renew, notes: e.target.value })} placeholder="Renewal terms, rate change reason" /></label>
            <div className="actions"><button type="button" onClick={() => setRenew(null)}>Cancel</button><button className="primary" disabled={busy}>Renew</button></div>
          </form>
        </Modal>
      )}
      {open && (
        <Modal title={`Policy #${open.number}: ${open.insured || ''}`} onClose={() => setOpen(null)}>
          <div className="stack">
            <p className="muted">{open.product} · {formatDate(open.start_date)} to {formatDate(open.end_date)} · sum insured <Amount value={open.sum_insured} /> · premium <Amount value={open.premium} /></p>
            {open.endorsements.length === 0 ? <p className="muted">No endorsements.</p> : (
              <div className="table-wrap"><table><thead><tr><th>No.</th><th>Effective</th><th>Change</th><th>Sum insured</th><th>Premium</th><th>Adjustment</th></tr></thead>
                <tbody>{open.endorsements.map((e: any) => (
                  <tr key={e.id}><td>{e.number}</td><td>{formatDate(e.effective_on)}</td><td className="wrap">{e.reason}{e.details && <div className="muted small">{e.details}</div>}</td>
                    <td><Amount value={e.old_sum_insured} /> → <Amount value={e.new_sum_insured} /></td><td><Amount value={e.old_premium} /> → <Amount value={e.new_premium} /></td><td><Amount value={e.premium_adjustment} /></td></tr>
                ))}</tbody></table></div>
            )}
          </div>
        </Modal>
      )}
    </div>
  );
}
