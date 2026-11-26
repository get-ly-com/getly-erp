import { useEffect, useState } from 'react';
import Link from 'next/link';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import SchedulerNav from '@/components/SchedulerNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { CLAIM_BADGE, ClinicGate, clinic, dateText, useClinicOverview } from '@/components/ClinicKit';
import { money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/scheduler.module.css';

// Insurance desk: the insurers a clinic bills, each patient's policy and member ID, manual eligibility
// checks (phone, portal, card), and claims with procedure and diagnosis codes through to remittance.
export default function Insurance() {
  return <AppShell><InsuranceApp /></AppShell>;
}

const STATUS: Record<string, string> = { draft: 'Draft', submitted: 'Submitted', approved: 'Approved', part_paid: 'Part paid', paid: 'Paid', rejected: 'Denied' };
const KINDS: Record<string, string> = { private: 'Private insurer', government: 'Government scheme', employer: 'Employer plan', tpa: 'Third-party administrator', other: 'Other' };
const RESULTS: Record<string, string> = { eligible: 'Eligible', not_eligible: 'Not eligible', pending: 'Pending' };
const RESULT_BADGE: Record<string, string> = { eligible: 'paid', not_eligible: 'rejected', pending: 'pending' };
const METHODS: Record<string, string> = { phone: 'Phone call', portal: 'Insurer portal', email: 'Email', card: 'Member card', other: 'Other' };
const hidePhone = s.hidePhone || '';
const today = () => new Date().toISOString().slice(0, 10);

type Proc = { code: string; description: string; quantity: string; charge: string };
const blankProc: Proc = { code: '', description: '', quantity: '1', charge: '' };

function InsuranceApp() {
  const { overview, error: gateError, reload: reloadGate } = useClinicOverview();
  const [data, setData] = useState<any | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState('claims');
  const [payer, setPayer] = useState<Record<string, any> | null>(null);
  const [policy, setPolicy] = useState<Record<string, any> | null>(null);
  const [check, setCheck] = useState<Record<string, any> | null>(null);
  const [claim, setClaim] = useState<Record<string, any> | null>(null);
  const [move, setMove] = useState<{ claim: any; to: string; data: Record<string, string> } | null>(null);
  const { busy, run } = useSubmit();

  const load = () => clinic('insurance').then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { if (overview?.level) load(); }, [overview?.level]);

  const act = (fn: string, params: Record<string, unknown>, done: string, after: () => void) => run(async () => {
    try { await clinic(fn, params); toast.success(done); after(); await load(); } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });

  const cur = data?.currency;
  const claims: any[] = data?.claims || [];
  const open = claims.filter((c) => ['submitted', 'approved', 'part_paid'].includes(c.status));
  const outstanding = open.reduce((n, c) => n + Number(c.amount_claimed || 0) - Number(c.amount_paid || 0), 0);
  const paid = claims.reduce((n, c) => n + Number(c.amount_paid || 0), 0);
  const denied = claims.filter((c) => c.status === 'rejected').length;
  const tabs: [string, string][] = [['claims', 'Claims'], ['policies', 'Policies and eligibility'], ['payers', 'Insurers']];

  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head">
        <div>
          <h1>Insurance</h1>
          <p className="muted">Insurers, patient policies and member IDs, eligibility checks, and claims from submission to remittance.</p>
        </div>
        {data?.can_write && (
          <div className="row-actions">
            <button onClick={() => setPolicy({ patient_id: '', payer_id: '', member_id: '', relationship: 'self', is_primary: 'true' })}>Add a policy</button>
            <button className="primary" onClick={() => setClaim({ patient_id: '', policy_id: '', invoice_id: '', service_date: today(), diagnosis: '', procedures: [{ ...blankProc }], notes: '' })}><Icon name="plus" size={16} />New claim</button>
          </div>
        )}
      </div>
      <ClinicGate overview={overview} error={gateError} reload={reloadGate}>
        {error && <ErrorNotice message={error} onRetry={load} />}
        {!data ? (error ? null : <SkeletonTable rows={5} columns={5} />) : (
          <>
            <div className="stats">
              <Stat label="Open claims" value={String(open.length)} />
              <Stat label="Awaiting payment" value={money(outstanding, cur)} />
              <Stat label="Paid by insurers" value={money(paid, cur)} />
              <Stat label="Denied" value={String(denied)} />
            </div>
            <div className={`tabs ${s.subnav}`} role="tablist" aria-label="Insurance sections">
              {tabs.map(([key, label]) => <button key={key} type="button" role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>)}
            </div>

            {tab === 'claims' && (
              <div className="card table-wrap">
                <table>
                  <thead><tr><th>Patient</th><th>Insurer</th><th className={hidePhone}>Codes</th><th className={hidePhone}>Invoice</th><th className="num">Claimed</th><th className={`num ${hidePhone}`}>Paid</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>
                    {claims.length === 0 && <tr><td colSpan={8}><EmptyState compact icon="money" title="No claims yet" line="File a claim with the procedure and diagnosis codes for a visit, then track it to payment." /></td></tr>}
                    {claims.map((c) => (
                      <tr key={c.id}>
                        <td><Link href={`/dashboard/scheduler/patient?id=${c.patient_id}`}><strong>{c.patient}</strong></Link><div className="muted small">{c.service_date ? dateText(c.service_date) : '—'}{c.claim_reference ? ` · ${c.claim_reference}` : ''}</div></td>
                        <td>{c.payer || c.insurer}<div className="muted small">{c.member_id || c.policy_number || ''}</div></td>
                        <td className={hidePhone}><span className="small">{(c.diagnosis_codes || []).join(', ') || '—'}</span><div className="muted small">{(c.procedures || []).map((p: any) => p.code).join(', ')}</div></td>
                        <td className={hidePhone}>{c.invoice_id ? <Link href={`/dashboard/accounting/invoice/${c.invoice_id}`}>{c.invoice_number}</Link> : '—'}</td>
                        <td className="num">{money(c.amount_claimed, cur)}</td>
                        <td className={`num ${hidePhone}`}>{c.amount_paid == null ? '—' : money(c.amount_paid, cur)}{c.remittance_ref && <div className="muted small">{c.remittance_ref}</div>}</td>
                        <td><span className={`badge ${CLAIM_BADGE[c.status]}`}>{STATUS[c.status]}</span>{c.denial_reason && <div className="muted small">{c.denial_reason}</div>}</td>
                        <td>
                          {data.can_write && (
                            <div className="row-actions">
                              {c.status === 'draft' && <button onClick={() => setClaim({ id: c.id, patient_id: c.patient_id, policy_id: c.policy_id || '', invoice_id: c.invoice_id || '', service_date: c.service_date || '', claim_reference: c.claim_reference || '', diagnosis: (c.diagnosis_codes || []).join(', '), procedures: (c.procedures || []).map((p: any) => ({ code: p.code, description: p.description, quantity: String(p.quantity), charge: String(p.charge) })), notes: c.notes || '' })}>Edit</button>}
                              {c.status === 'draft' && <button onClick={() => setMove({ claim: c, to: 'submitted', data: { date: today(), claim_reference: c.claim_reference || '' } })}>Submit</button>}
                              {c.status === 'submitted' && <button onClick={() => setMove({ claim: c, to: 'approved', data: { date: today(), amount_approved: String(c.amount_claimed) } })}>Approve</button>}
                              {['submitted', 'approved', 'part_paid'].includes(c.status) && <button onClick={() => setMove({ claim: c, to: 'paid', data: { date: today(), amount_paid: String(Number(c.amount_approved ?? c.amount_claimed) - Number(c.amount_paid || 0)), remittance_ref: '' } })}>Record payment</button>}
                              {['submitted', 'approved'].includes(c.status) && <button className="ghost" onClick={() => setMove({ claim: c, to: 'rejected', data: { date: today(), denial_reason: '' } })}>Deny</button>}
                              {c.status === 'rejected' && <button onClick={() => act('claim_status', { p_claim: c.id, p_status: 'draft', p_data: {} }, 'Claim reopened as a draft', () => {})}>Reopen</button>}
                            </div>
                          )}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}

            {tab === 'policies' && (
              <div className="card table-wrap">
                <table>
                  <thead><tr><th>Patient</th><th>Insurer and plan</th><th>Member ID</th><th className={hidePhone}>Valid</th><th>Last check</th><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>
                    {data.policies.length === 0 && <tr><td colSpan={6}><EmptyState compact icon="docs" title="No policies yet" line="Add each patient's insurer and member ID so claims and eligibility checks have them." /></td></tr>}
                    {data.policies.map((o: any) => (
                      <tr key={o.id}>
                        <td><strong>{o.patient}</strong>{!o.is_primary && <div className="muted small">Secondary</div>}</td>
                        <td>{o.payer}<div className="muted small">{o.plan_name || ''}{o.group_number ? ` · group ${o.group_number}` : ''}</div></td>
                        <td>{o.member_id}</td>
                        <td className={hidePhone}>{o.valid_from ? dateText(o.valid_from) : '—'} to {o.valid_to ? dateText(o.valid_to) : '—'}</td>
                        <td>{o.last_check ? <><span className={`badge ${RESULT_BADGE[o.last_check.result]}`}>{RESULTS[o.last_check.result]}</span><div className="muted small">{dateText(o.last_check.checked_on)}{o.last_check.reference ? ` · ${o.last_check.reference}` : ''}</div></> : <span className="muted">Not checked</span>}</td>
                        <td>{data.can_write && <div className="row-actions">
                          <button onClick={() => setCheck({ policy_id: o.id, label: `${o.patient}, ${o.payer}`, checked_on: today(), method: 'phone', result: 'eligible' })}>Record check</button>
                          <button className="ghost" onClick={() => setPolicy(Object.fromEntries(Object.entries(o).filter(([k]) => !['checks', 'last_check'].includes(k)).map(([k, v]) => [k, v == null ? '' : String(v)])))}>Edit</button>
                        </div>}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}

            {tab === 'payers' && (
              <div className="stack">
                {data.can_write && overview?.can_manage && <div><button className="primary" onClick={() => setPayer({ name: '', kind: 'private', is_active: 'true' })}><Icon name="plus" size={16} />Add an insurer</button></div>}
                <div className="card table-wrap">
                  <table>
                    <thead><tr><th>Insurer</th><th className={hidePhone}>Type</th><th className={hidePhone}>Contact</th><th className="num">Policies</th><th className="num">Outstanding</th><th><span className="sr-only">Actions</span></th></tr></thead>
                    <tbody>
                      {data.payers.length === 0 && <tr><td colSpan={6}><EmptyState compact icon="money" title="No insurers yet" line="Add the insurers and schemes your patients are covered by." /></td></tr>}
                      {data.payers.map((y: any) => (
                        <tr key={y.id}>
                          <td><strong>{y.name}</strong>{y.payer_code && <div className="muted small">Payer ID {y.payer_code}</div>}{!y.is_active && <div className="muted small">Not in use</div>}</td>
                          <td className={hidePhone}>{KINDS[y.kind]}{y.submit_within_days && <div className="muted small">Claim within {y.submit_within_days} days</div>}</td>
                          <td className={hidePhone}>{y.phone || '—'}<div className="muted small">{y.email || ''}</div></td>
                          <td className="num">{y.policies}</td>
                          <td className="num">{money(y.outstanding, cur)}<div className="muted small">{y.open_claims} open</div></td>
                          <td>{overview?.can_manage && <button onClick={() => setPayer(Object.fromEntries(Object.entries(y).map(([k, v]) => [k, v == null ? '' : String(v)])))}>Edit</button>}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              </div>
            )}
          </>
        )}
      </ClinicGate>

      {payer && (
        <Modal title={payer.id ? 'Edit insurer' : 'Add an insurer'} onClose={() => setPayer(null)}>
          <form onSubmit={(e) => { e.preventDefault(); act('payer_save', { p_payer: payer }, 'Insurer saved', () => setPayer(null)); }}>
            <div className="form-grid">
              <label>Name<input required maxLength={200} value={payer.name} onChange={(e) => setPayer({ ...payer, name: e.target.value })} /></label>
              <label>Payer ID<input maxLength={40} value={payer.payer_code || ''} onChange={(e) => setPayer({ ...payer, payer_code: e.target.value })} /></label>
              <label>Type<select value={payer.kind} onChange={(e) => setPayer({ ...payer, kind: e.target.value })}>{Object.entries(KINDS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
              <label>Claim within (days)<input inputMode="numeric" value={payer.submit_within_days || ''} onChange={(e) => setPayer({ ...payer, submit_within_days: e.target.value })} /></label>
              <label>Phone<input maxLength={40} value={payer.phone || ''} onChange={(e) => setPayer({ ...payer, phone: e.target.value })} /></label>
              <label>Claims email<input type="email" maxLength={200} value={payer.email || ''} onChange={(e) => setPayer({ ...payer, email: e.target.value })} /></label>
              <label className="span-2">Claims address<input maxLength={500} value={payer.claims_address || ''} onChange={(e) => setPayer({ ...payer, claims_address: e.target.value })} /></label>
              <label className="span-2">Notes<textarea maxLength={2000} value={payer.notes || ''} onChange={(e) => setPayer({ ...payer, notes: e.target.value })} /></label>
              <label className="check"><input type="checkbox" checked={payer.is_active !== 'false'} onChange={(e) => setPayer({ ...payer, is_active: String(e.target.checked) })} />In use</label>
            </div>
            <div className="modal-actions"><button type="button" onClick={() => setPayer(null)}>Cancel</button><button className="primary" disabled={busy}>Save insurer</button></div>
          </form>
        </Modal>
      )}

      {policy && data && (
        <Modal title={policy.id ? 'Edit policy' : 'Add a policy'} onClose={() => setPolicy(null)}>
          <form onSubmit={(e) => { e.preventDefault(); act('policy_save', { p_policy: policy }, 'Policy saved', () => setPolicy(null)); }}>
            <div className="form-grid">
              <label>Patient<select required value={policy.patient_id} onChange={(e) => setPolicy({ ...policy, patient_id: e.target.value })}><option value="">Choose…</option>{data.patients.map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
              <label>Insurer<select required value={policy.payer_id} onChange={(e) => setPolicy({ ...policy, payer_id: e.target.value })}><option value="">Choose…</option>{data.payers.filter((y: any) => y.is_active || y.id === policy.payer_id).map((y: any) => <option key={y.id} value={y.id}>{y.name}</option>)}</select></label>
              <label>Member ID<input required maxLength={80} value={policy.member_id} onChange={(e) => setPolicy({ ...policy, member_id: e.target.value })} /></label>
              <label>Group number<input maxLength={80} value={policy.group_number || ''} onChange={(e) => setPolicy({ ...policy, group_number: e.target.value })} /></label>
              <label>Plan<input maxLength={200} value={policy.plan_name || ''} onChange={(e) => setPolicy({ ...policy, plan_name: e.target.value })} /></label>
              <label>Policy holder<input maxLength={200} value={policy.holder_name || ''} onChange={(e) => setPolicy({ ...policy, holder_name: e.target.value })} /></label>
              <label>Patient is the holder's<select value={policy.relationship} onChange={(e) => setPolicy({ ...policy, relationship: e.target.value })}><option value="self">Self</option><option value="spouse">Spouse</option><option value="child">Child</option><option value="other">Other</option></select></label>
              <label>Valid from<input type="date" value={policy.valid_from || ''} onChange={(e) => setPolicy({ ...policy, valid_from: e.target.value })} /></label>
              <label>Valid to<input type="date" value={policy.valid_to || ''} onChange={(e) => setPolicy({ ...policy, valid_to: e.target.value })} /></label>
              <label>Copay<input inputMode="decimal" value={policy.copay || ''} onChange={(e) => setPolicy({ ...policy, copay: e.target.value })} /></label>
              <label>Coinsurance %<input inputMode="decimal" value={policy.coinsurance_pct || ''} onChange={(e) => setPolicy({ ...policy, coinsurance_pct: e.target.value })} /></label>
              <label className="check"><input type="checkbox" checked={policy.is_primary !== 'false'} onChange={(e) => setPolicy({ ...policy, is_primary: String(e.target.checked) })} />Primary cover</label>
            </div>
            <div className="modal-actions"><button type="button" onClick={() => setPolicy(null)}>Cancel</button><button className="primary" disabled={busy}>Save policy</button></div>
          </form>
        </Modal>
      )}

      {check && (
        <Modal title="Record an eligibility check" onClose={() => setCheck(null)}>
          <form onSubmit={(e) => { e.preventDefault(); const { label, ...rest } = check; act('eligibility_save', { p_check: rest }, 'Eligibility check saved', () => setCheck(null)); }}>
            <p className="muted">{check.label}. Record what the insurer told you; nothing is sent to a clearinghouse.</p>
            <div className="form-grid">
              <label>Checked on<input type="date" required value={check.checked_on} onChange={(e) => setCheck({ ...check, checked_on: e.target.value })} /></label>
              <label>How<select value={check.method} onChange={(e) => setCheck({ ...check, method: e.target.value })}>{Object.entries(METHODS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
              <label>Result<select value={check.result} onChange={(e) => setCheck({ ...check, result: e.target.value })}>{Object.entries(RESULTS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
              <label>Reference<input maxLength={80} value={check.reference || ''} onChange={(e) => setCheck({ ...check, reference: e.target.value })} /></label>
              <label>Spoke to<input maxLength={120} value={check.spoke_to || ''} onChange={(e) => setCheck({ ...check, spoke_to: e.target.value })} /></label>
              <label>Deductible left<input inputMode="decimal" value={check.deductible_left || ''} onChange={(e) => setCheck({ ...check, deductible_left: e.target.value })} /></label>
              <label className="span-2">Notes<textarea maxLength={2000} value={check.notes || ''} onChange={(e) => setCheck({ ...check, notes: e.target.value })} /></label>
            </div>
            <div className="modal-actions"><button type="button" onClick={() => setCheck(null)}>Cancel</button><button className="primary" disabled={busy}>Save check</button></div>
          </form>
        </Modal>
      )}

      {claim && data && (
        <Modal title={claim.id ? 'Edit claim' : 'New insurance claim'} onClose={() => setClaim(null)}>
          <form onSubmit={(e) => {
            e.preventDefault();
            const { diagnosis, procedures, ...rest } = claim;
            act('claim_file', { p_claim: { ...rest, diagnosis_codes: String(diagnosis).split(/[,\s]+/).filter(Boolean), procedures } }, 'Claim saved as a draft', () => setClaim(null));
          }}>
            <div className="form-grid">
              <label>Patient<select required value={claim.patient_id} onChange={(e) => setClaim({ ...claim, patient_id: e.target.value, policy_id: '' })}><option value="">Choose…</option>{data.patients.map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
              <label>Policy<select required value={claim.policy_id} onChange={(e) => setClaim({ ...claim, policy_id: e.target.value })}><option value="">Choose…</option>{data.policies.filter((o: any) => o.patient_id === claim.patient_id).map((o: any) => <option key={o.id} value={o.id}>{o.payer} · {o.member_id}</option>)}</select></label>
              <label>Date of service<input type="date" value={claim.service_date} onChange={(e) => setClaim({ ...claim, service_date: e.target.value })} /></label>
              <label>Patient invoice<select value={claim.invoice_id} onChange={(e) => setClaim({ ...claim, invoice_id: e.target.value })}><option value="">None</option>{data.invoices.map((i: any) => <option key={i.id} value={i.id}>{i.number} · {i.customer} · {money(i.amount, cur)}</option>)}</select></label>
              <label className="span-2">Diagnosis codes (ICD-10)<input required placeholder="E11.9, Z13.1" value={claim.diagnosis} onChange={(e) => setClaim({ ...claim, diagnosis: e.target.value })} /></label>
            </div>
            <fieldset>
              <legend>Procedures</legend>
              {claim.procedures.map((p: Proc, i: number) => {
                const set = (patch: Partial<Proc>) => setClaim({ ...claim, procedures: claim.procedures.map((q: Proc, j: number) => j === i ? { ...q, ...patch } : q) });
                return (
                  <div key={i} className="form-grid">
                    <label>Code<input required={i === 0} maxLength={20} placeholder="99214" value={p.code} onChange={(e) => set({ code: e.target.value })} /></label>
                    <label>Description<input maxLength={200} value={p.description} onChange={(e) => set({ description: e.target.value })} /></label>
                    <label>Qty<input inputMode="decimal" value={p.quantity} onChange={(e) => set({ quantity: e.target.value })} /></label>
                    <label>Charge<input inputMode="decimal" value={p.charge} onChange={(e) => set({ charge: e.target.value })} /></label>
                  </div>
                );
              })}
              <button type="button" className="ghost" onClick={() => setClaim({ ...claim, procedures: [...claim.procedures, { ...blankProc }] })}>Add a procedure</button>
              <p className="muted small">Claim total {money(claim.procedures.reduce((n: number, p: Proc) => n + (Number(p.quantity) || 0) * (Number(p.charge) || 0), 0), cur)}</p>
            </fieldset>
            <label>Notes<textarea maxLength={2000} value={claim.notes} onChange={(e) => setClaim({ ...claim, notes: e.target.value })} /></label>
            <div className="modal-actions"><button type="button" onClick={() => setClaim(null)}>Cancel</button><button className="primary" disabled={busy}>Save draft</button></div>
          </form>
        </Modal>
      )}

      {move && (
        <Modal title={{ submitted: 'Submit claim', approved: 'Approve claim', paid: 'Record insurer payment', rejected: 'Deny claim' }[move.to] || 'Update claim'} onClose={() => setMove(null)}>
          <form onSubmit={(e) => { e.preventDefault(); act('claim_status', { p_claim: move.claim.id, p_status: move.to, p_data: move.data }, 'Claim updated', () => setMove(null)); }}>
            <p className="muted">{move.claim.patient} · {move.claim.payer || move.claim.insurer} · {money(move.claim.amount_claimed, cur)}</p>
            <div className="form-grid">
              <label>Date<input type="date" required value={move.data.date} onChange={(e) => setMove({ ...move, data: { ...move.data, date: e.target.value } })} /></label>
              {move.to === 'submitted' && <label>Insurer claim reference<input maxLength={80} value={move.data.claim_reference} onChange={(e) => setMove({ ...move, data: { ...move.data, claim_reference: e.target.value } })} /></label>}
              {move.to === 'approved' && <label>Amount approved<input inputMode="decimal" required value={move.data.amount_approved} onChange={(e) => setMove({ ...move, data: { ...move.data, amount_approved: e.target.value } })} /></label>}
              {move.to === 'paid' && <>
                <label>Amount paid<input inputMode="decimal" required value={move.data.amount_paid} onChange={(e) => setMove({ ...move, data: { ...move.data, amount_paid: e.target.value } })} /></label>
                <label>Remittance advice reference<input required maxLength={80} value={move.data.remittance_ref} onChange={(e) => setMove({ ...move, data: { ...move.data, remittance_ref: e.target.value } })} /></label>
              </>}
              {move.to === 'rejected' && <label className="span-2">Denial reason<input required maxLength={500} placeholder="CO-197: pre-authorisation not obtained" value={move.data.denial_reason} onChange={(e) => setMove({ ...move, data: { ...move.data, denial_reason: e.target.value } })} /></label>}
            </div>
            {move.to === 'paid' && move.claim.invoice_id && <p className="muted small">Record the money against invoice {move.claim.invoice_number} in <Link href={`/dashboard/accounting/invoice/${move.claim.invoice_id}`}>Accounting</Link> when it lands in the bank.</p>}
            <div className="modal-actions"><button type="button" onClick={() => setMove(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}
