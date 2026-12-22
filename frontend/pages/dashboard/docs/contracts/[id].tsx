import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import BrandedDocument, { useDocumentBranding } from '@/components/BrandedDocument';
import DocsNav from '@/components/DocsNav';
import Modal from '@/components/Modal';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { queryId, today } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import { CONTRACT_STATUS, KIND_LABEL, RC_STATUS, cur, day, daysUntil, errorText, inDays, pill } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';
import r from '@/styles/revenue.module.css';
import d from '@/styles/docs.module.css';
import Icon from '@/components/Icon';
import { SIGNER_STATUS } from '@/components/DocsUi';
import { contractLabel, type Clm, type KeyDate } from './index';
import { confirmDialog } from '@/components/ConfirmDialog';
import { ClauseCheck } from '@/components/ClausePlaybook';
import ContractShare from '@/components/ContractShare';
import ContractRedline from '@/components/ContractRedline';
import ContractPlaybookReview from '@/components/ContractPlaybookReview';
import ContractPerformance from '@/components/ContractPerformance';
import RelatedSheets from '@/components/sheets/RelatedSheets';

export default function ContractPage() {
  return <AppShell><ContractApp /></AppShell>;
}

type Detail = {
  contract: any; company: string; missing: string[]; key_dates: KeyDate[] | null; customer: string | null; vendor: string | null;
  deal: { id: string; title: string } | null; template: string | null; owner_name: string | null;
  sign_request: { id: string; title: string; status: string; sent_at: string | null; completed_at: string | null; signers: { name: string; status: string }[] | null } | null;
  versions: { version: number; title: string; body: string; note: string | null; created_at: string; by: string | null }[];
  approvals: { id: string; round: number; position: number; approver_id: string | null; approver: string; status: string; note: string | null; decided_at: string | null; my_turn: boolean }[];
  obligations: { id: string; title: string; party: 'us' | 'them'; owner_id: string | null; owner: string | null; due_date: string; repeat: string; status: string; done_at: string | null; notes: string | null }[];
  events: { kind: string; detail: string | null; created_at: string; by: string | null }[];
  revenue_contracts: { id: string; number: number; name: string; status: string }[];
};

const REPEAT: Record<string, string> = { none: 'Once', monthly: 'Every month', quarterly: 'Every quarter', yearly: 'Every year' };

// Shows the text with unfilled {{placeholders}} picked out
function Paper({ text }: { text: string }) {
  const parts = text.split(/(\{\{\s*[A-Za-z0-9_]+\s*\}\})/g);
  return <pre className={r.paper}>{parts.map((p, i) => (/^\{\{/.test(p) ? <span key={i} className={r.placeholder}>{p}</span> : p))}</pre>;
}

function ContractApp() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const canEdit = useAccount()?.canEdit !== false;
  const [data, setData] = useState<Detail | null>(null);
  const [members, setMembers] = useState<Clm['members']>([]);
  const [error, setError] = useState('');
  const [dialog, setDialog] = useState<'details' | 'submit' | 'link' | 'paper' | 'end' | 'obligation' | null>(null);
  const [editing, setEditing] = useState(false);
  const [body, setBody] = useState('');
  const [versionNote, setVersionNote] = useState('');
  const [note, setNote] = useState('');
  const [showVersion, setShowVersion] = useState<number | null>(null);
  const [tick, setTick] = useState(0);
  const brand = useDocumentBranding();

  const load = useCallback(async () => {
    if (!id) return;
    try {
      const [detail, overview] = await Promise.all([rpc<Detail>('revenue', 'contract_detail', { p_id: id }), rpc<Clm>('revenue', 'clm_overview')]);
      setData(detail);
      setMembers(overview.members);
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, [id]);
  useEffect(() => { load(); }, [load]);
  const changed = useCallback(() => { setTick((t) => t + 1); load(); }, [load]);

  const { busy, run } = useSubmit();
  const act = (fn: string, params: Record<string, unknown>, done: string, detail?: string) => run(async () => {
    try {
      await rpc('revenue', fn, { p_id: id, ...params });
      toast.success(done, detail ? { detail } : undefined);
      setNote('');
      await load();
      return true;
    } catch (err) { toast.error('That didn’t work', { detail: errorText(err) }); return false; }
  });
  const status = (action: string, extra: Record<string, unknown> = {}, done = 'Saved') => act('set_contract_status', { p_action: action, p_data: extra }, done);

  if (error && !data) return <div className={`stack ${d.page}`}><DocsNav /><ErrorNotice title="This contract didn’t load" message={error} onRetry={load} /><p><Link href="/dashboard/docs/contracts">Back to contracts</Link></p></div>;
  if (!data) return <div className={`stack ${d.page}`} aria-busy="true"><DocsNav /><div className="card"><SkeletonText lines={10} /></div></div>;

  const c = data.contract;
  const [cls, label] = pill(CONTRACT_STATUS, c.status);
  const round = Math.max(0, ...data.approvals.map((a) => a.round));
  const steps = data.approvals.filter((a) => a.round === round);
  const myStep = steps.find((a) => a.my_turn);
  const party = c.customer_id ? data.customer : c.vendor_id ? data.vendor : null;
  const upcoming = (data.key_dates || []).find((k) => k.on_date >= today()) || null;
  const lateObligations = data.obligations.filter((o) => o.status === 'open' && o.due_date < today());
  const signers = data.sign_request?.signers || [];
  const signedCount = signers.filter((s) => s.status === 'signed').length;
  // One sentence that says what should happen next with this contract
  const nextStep: { tone: 'warn' | 'good' | 'plain'; text: string } | null =
    c.status === 'draft' ? { tone: data.missing.length ? 'warn' : 'plain', text: data.missing.length ? `Fill in ${data.missing.length} missing ${data.missing.length === 1 ? 'value' : 'values'}, then send it for approval.` : 'Ready to send for approval.' }
      : c.status === 'in_review' ? (myStep ? { tone: 'warn', text: 'Your approval is needed. Approve it or ask for changes below.' } : { tone: 'plain', text: `Waiting for ${steps.find((s) => s.status === 'pending')?.approver || 'an approver'} to approve.` })
        : c.status === 'approved' ? { tone: 'warn', text: 'Approved and not signed yet. Send it for e-signature or mark it signed on paper.' }
          : c.status === 'out_for_signature' ? { tone: 'warn', text: signers.length ? `Not signed yet: ${signedCount} of ${signers.length} signatures in.` : 'Out for signature and not signed yet.' }
            : c.status === 'active' && lateObligations.length ? { tone: 'warn', text: `${lateObligations.length} ${lateObligations.length === 1 ? 'obligation is' : 'obligations are'} overdue.` }
              : c.status === 'active' && upcoming && (daysUntil(upcoming.on_date) ?? 999) <= c.alert_days ? { tone: 'warn', text: `${upcoming.label} ${inDays(upcoming.on_date)} (${day(upcoming.on_date)}). Decide now whether to renew or give notice.` }
                : c.status === 'active' ? { tone: 'good', text: upcoming ? `Active. Next key date: ${upcoming.label.toLowerCase()} ${day(upcoming.on_date)}.` : 'Active. Nothing needs doing.' }
                  : null;

  const saveText = () => run(async () => {
    try {
      await rpc('revenue', 'save_contract', { p_id: c.id, p_data: { ...c, body, version_note: versionNote } });
      toast.success('Saved as a new version', { detail: versionNote || undefined });
      setEditing(false);
      setVersionNote('');
      await load();
    } catch (err) { toast.error('Could not save', { detail: errorText(err) }); }
  });

  return (
    <div className={`stack ${d.page}`}>
      <div className="no-print"><DocsNav /></div>
      <div className="page-head no-print">
        <div>
          <h1>{contractLabel(c.number)} {c.title} <span className={`badge ${cls}`}>{label}</span></h1>
          <p className="muted">{KIND_LABEL[c.kind]} contract with {c.counterparty}{party && party !== c.counterparty ? ` (${party})` : ''}
            {data.deal && <> · deal <Link href={`/dashboard/crm/deal/${data.deal.id}`}>{data.deal.title}</Link></>}
            {data.template && <> · from {data.template}</>} · version {c.version}</p>
        </div>
        <div className="row-actions">
          {canEdit && c.status === 'draft' && <>
            <button className={editing ? '' : 'primary'} onClick={() => setDialog('submit')}>Send for approval</button>
            <button onClick={() => { setBody(c.body); setEditing(true); }}>Edit the text</button>
            <button onClick={() => setDialog('details')}>Edit details</button>
            <button className="danger" disabled={busy} onClick={async () => {
              if (!(await confirmDialog('Delete this draft? This can’t be undone.'))) return;
              try { await rpc('revenue', 'delete_contract', { p_id: c.id }); router.push('/dashboard/docs/contracts'); } catch (err) { toast.error('Could not delete', { detail: errorText(err) }); }
            }}>Delete</button>
          </>}
          {canEdit && c.status === 'approved' && <>
            <button className="primary" onClick={() => router.push(`/dashboard/docs/sign-builder?type=contract&id=${c.id}`)}>Send for e-signature</button>
            <button onClick={() => setDialog('link')}>Link a signing request</button>
            <button onClick={() => setDialog('paper')}>Signed on paper</button>
          </>}
          {canEdit && c.status === 'out_for_signature' && <button onClick={() => setDialog('paper')}>Signed on paper</button>}
          {canEdit && ['in_review', 'approved', 'out_for_signature'].includes(c.status) && <button disabled={busy} onClick={async () => { if ((await confirmDialog('Move this contract back to draft? Approvals and any signing in progress start again.'))) status('draft', {}, 'Back to draft'); }}>Back to draft</button>}
          {canEdit && c.status === 'active' && <>
            <button onClick={() => setDialog('details')}>Edit details</button>
            {c.end_date && <button disabled={busy} onClick={async () => { if ((await confirmDialog(`Renew for ${c.renewal_months} months now?`))) status('renew', {}, 'Renewed'); }}>Renew now</button>}
            <button className="danger" onClick={() => setDialog('end')}>End contract</button>
          </>}
          {canEdit && c.status === 'expired' && c.end_date && <button disabled={busy} onClick={() => status('renew', {}, 'Renewed')}>Renew</button>}
          <button className="always" disabled={editing || !c.body} title={editing ? 'Save or cancel your changes first' : undefined} onClick={() => window.print()}>Print or save as PDF</button>
        </div>
      </div>

      {nextStep && (
        <div className={`card no-print ${d.attention} ${nextStep.tone === 'good' ? d.allClear : ''}`} style={nextStep.tone === 'plain' ? { borderLeftColor: 'var(--accent)' } : undefined} role="status">
          <h2><Icon name={nextStep.tone === 'good' ? 'check' : nextStep.tone === 'warn' ? 'warn' : 'info'} size={16} /> Next step</h2>
          <p style={{ margin: 0 }}>{nextStep.text}</p>
        </div>
      )}

      {data.missing.length > 0 && <p className="notice no-print">Still to fill in before approval: {data.missing.map((m) => <code key={m} className={r.placeholder} style={{ marginRight: 6 }}>{`{{${m}}}`}</code>)}. Edit the text to replace them.</p>}

      <div className={r.grid}>
        <section className="card no-print">
          <h3 className={r.title}>Key dates</h3>
          <dl className={r.facts}>
            <div><dt>Starts</dt><dd>{day(c.start_date)}</dd></div>
            <div><dt>Ends</dt><dd>{c.end_date ? day(c.end_date) : 'No end date'}</dd></div>
            <div><dt>Notice</dt><dd>{c.notice_days} days</dd></div>
            <div><dt>Renews</dt><dd>{c.auto_renew ? `Yes, ${c.renewal_months} months at a time` : 'No'}</dd></div>
            <div><dt>Value</dt><dd>{c.value === null ? '-' : cur(c.value, c.currency)}</dd></div>
            <div><dt>Owner</dt><dd>{data.owner_name || '-'}</dd></div>
          </dl>
          {(data.key_dates || []).length > 0 && (
            <ul className={r.steps} style={{ marginTop: 'var(--s-3)' }}>
              {(data.key_dates || []).map((k) => (
                <li key={k.kind} className={k.on_date < today() ? 'done' : ''}><span><strong>{k.label}</strong> {day(k.on_date)} <span className="muted small">{inDays(k.on_date)}</span></span></li>
              ))}
            </ul>
          )}
          <p className="muted small">{c.owner_id ? 'The owner' : 'Owners and admins'} get an alert {c.alert_days} days before each key date. Alerts appear under the bell; nothing is emailed.</p>
        </section>

        <section className="card no-print">
          <h3 className={r.title}>Approval and signature</h3>
          {steps.length === 0 ? <p className="muted">Not sent for approval yet.</p> : (
            <ul className={r.steps}>
              {steps.map((s) => (
                <li key={s.id} className={s.status === 'approved' ? 'done' : s.status === 'pending' ? 'now' : s.status === 'rejected' ? 'no' : ''}>
                  <span><strong>{s.approver}</strong> {s.status === 'approved' ? `approved ${day(s.decided_at)}` : s.status === 'rejected' ? `asked for changes ${day(s.decided_at)}` : s.status === 'pending' ? 'to approve now' : s.status === 'skipped' ? 'not needed' : 'next'}
                    {s.note && <div className="muted small">“{s.note}”</div>}</span>
                </li>
              ))}
            </ul>
          )}
          {myStep && canEdit && (
            <div className={r.row} style={{ marginTop: 'var(--s-3)' }}>
              <input aria-label="Note for the approval decision" style={{ flex: 1, minWidth: 0 }} maxLength={1000} placeholder="A note (needed to ask for changes)" value={note} onChange={(e) => setNote(e.target.value)} />
              <button className="primary" disabled={busy} onClick={() => act('decide_contract', { p_approve: true, p_note: note }, 'Approved')}>Approve</button>
              <button className="danger" disabled={busy} onClick={() => act('decide_contract', { p_approve: false, p_note: note }, 'Sent back to draft')}>Ask for changes</button>
            </div>
          )}
          {data.sign_request && (
            <div style={{ marginTop: 'var(--s-3)' }}>
              <p style={{ margin: 0 }}>Signing request <Link href={`/dashboard/docs/sign?open=${data.sign_request.id}`}>{data.sign_request.title}</Link> <span className={`badge ${data.sign_request.status === 'completed' ? 'paid' : data.sign_request.status === 'sent' ? 'sent' : ''}`}>{data.sign_request.status === 'completed' ? 'Signed' : data.sign_request.status === 'sent' ? 'Waiting for signatures' : 'Draft, not sent yet'}</span></p>
              {signers.length > 0 && <p className="small" style={{ margin: '4px 0' }}>{signedCount} of {signers.length} signed</p>}
              {signers.map((s, i) => <div key={i} className="muted small">{s.name}: {SIGNER_STATUS[s.status]?.[1] || s.status}</div>)}
              {data.sign_request.status === 'draft' && <p className="muted small">Open it in E-sign to place the fields and send it. The contract becomes active by itself once everyone signs.</p>}
            </div>
          )}
          {c.signed_at && <p className={r.sub}>Signed {day(c.signed_at)}.</p>}
          {c.status === 'terminated' && <p className={r.sub}>Ended {day(c.terminated_on)}{c.termination_note ? `: ${c.termination_note}` : ''}.</p>}
          {data.revenue_contracts.length > 0 && <p className="small">Revenue: {data.revenue_contracts.map((rc) => <Link key={rc.id} href={`/dashboard/revenue/contracts/${rc.id}`} style={{ marginRight: 8 }}>RC-{String(rc.number).padStart(4, '0')} <span className={`badge ${pill(RC_STATUS, rc.status)[0]}`}>{pill(RC_STATUS, rc.status)[1]}</span></Link>)}</p>}
        </section>
      </div>

      {editing || !c.body ? (
        <section className="card no-print">
          <h3 className={r.title}>The contract <span className="muted small">Version {c.version}</span></h3>
          {editing ? <div className={r.stack}>
            <textarea className={r.editor} value={body} onChange={(e) => setBody(e.target.value)} aria-label="Contract text" />
            <div className={r.row}>
              <input aria-label="What changed in this version" style={{ flex: 1, minWidth: 0 }} maxLength={500} placeholder="What changed? (kept with the version)" value={versionNote} onChange={(e) => setVersionNote(e.target.value)} />
              <button className="primary" disabled={busy} aria-busy={busy} onClick={saveText}>{busy ? 'Saving…' : 'Save new version'}</button>
              <button onClick={() => setEditing(false)}>Cancel</button>
            </div>
          </div> : <p className="muted">No text yet. Edit the text to write it.</p>}
        </section>
      ) : (
        <BrandedDocument kind="contract" brand={brand} fallbackName={data.company} number={contractLabel(c.number)}
          meta={[['Starts', c.start_date ? day(c.start_date) : null], ['Ends', c.end_date ? day(c.end_date) : null], ['Version', String(c.version)]]}
          parties={[{ label: 'With', lines: [c.counterparty, party && party !== c.counterparty ? party : null] }]}
          coverTitle={c.title} preparedFor={c.counterparty} coverDetails={[contractLabel(c.number), c.start_date ? day(c.start_date) : ''].filter(Boolean).join('  ·  ')}>
          <ContractRedline contractId={c.id} title={c.title} body={c.body} status={c.status} canEdit={canEdit} refresh={tick} onChange={changed} fallback={<Paper text={c.body} />} />
        </BrandedDocument>
      )}

      {c.body ? <ContractPlaybookReview contractId={c.id} version={c.version} status={c.status} canEdit={canEdit} refresh={tick} onChange={changed} />
        : c.template_id && <ClauseCheck contractId={c.id} version={c.version} />}
      {['active', 'expired', 'terminated'].includes(c.status) && <ContractPerformance contractId={c.id} canEdit={canEdit} />}

      {!['terminated', 'expired'].includes(c.status) && <ContractShare contractId={c.id} canEdit={canEdit} hasText={!!c.body} refresh={tick} onChange={changed} />}

      <div className={`${r.grid} no-print`}>
        <section className="card">
          <div className={r.between}>
            <h3 className={r.title}>Obligations <span className="muted small">What each side has promised to do</span></h3>
            {canEdit && <button className="small" onClick={() => setDialog('obligation')}>Add</button>}
          </div>
          {data.obligations.length === 0 ? <p className="muted">None tracked yet.</p> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th scope="col">What</th><th scope="col" className={d.hideSm}>Who</th><th scope="col">Due</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {data.obligations.map((o) => (
                    <tr key={o.id}>
                      <td className="wrap">{o.status === 'done' ? <s>{o.title}</s> : o.title}<div className="muted small">{REPEAT[o.repeat]}{o.owner ? `, ${o.owner}` : ''}</div></td>
                      <td className={d.hideSm}>{o.party === 'us' ? 'Us' : c.counterparty}</td>
                      <td>{o.status === 'done' ? <span className="badge paid">Done {day(o.done_at)}</span> : <span className={o.due_date < today() ? `${d.flag} ${d.flagBad}` : ''}>{o.due_date < today() && <Icon name="warn" size={14} />}<span>{o.due_date < today() && 'Overdue: '}{day(o.due_date)}<span className="small" style={{ display: 'block' }}>{inDays(o.due_date)}</span></span></span>}</td>
                      <td>{canEdit && o.status === 'open' && <div className="row-actions">
                        <button className="small" disabled={busy} onClick={() => act('complete_contract_obligation', { p_id: o.id }, 'Marked done', o.repeat !== 'none' ? 'The next one is scheduled' : undefined)}>Done</button>
                        <button className="small danger" disabled={busy} onClick={async () => { if ((await confirmDialog(`Remove “${o.title}”? This can’t be undone.`))) act('delete_contract_obligation', { p_id: o.id }, 'Removed'); }}>Remove</button>
                      </div>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </section>

        <RelatedSheets kind="contract" id={c.id} name={c.title} />

        <section className="card">
          <h3 className={r.title}>Versions</h3>
          <div className="table-wrap">
            <table>
              <thead><tr><th scope="col">Version</th><th scope="col">Saved</th><th scope="col" className={d.hideSm}>Note</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {data.versions.map((v) => (
                  <tr key={v.version}>
                    <td>v{v.version}{v.version === c.version && <> <span className="badge new">Current</span></>}</td>
                    <td>{day(v.created_at)}<div className="muted small">{v.by}</div></td>
                    <td className={`wrap ${d.hideSm}`}>{v.note || '-'}</td>
                    <td><div className="row-actions">
                      <button className="small" aria-label={`Read version ${v.version}`} onClick={() => setShowVersion(v.version)}>Read</button>
                      {canEdit && c.status === 'draft' && v.version !== c.version && <button className="small" disabled={busy} onClick={() => act('restore_contract_version', { p_version: v.version }, 'Version restored', `Saved as version ${c.version + 1}`)}>Restore</button>}
                    </div></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <h3 className={r.title} style={{ marginTop: 'var(--s-4)' }}>History</h3>
          <ul className={r.steps}>
            {data.events.map((e, i) => <li key={i} className="done"><span>{e.detail || e.kind} <span className="muted small">{day(e.created_at)}{e.by ? `, ${e.by}` : ''}</span></span></li>)}
          </ul>
        </section>
      </div>

      {showVersion !== null && (
        <Modal title={`Version ${showVersion}`} onClose={() => setShowVersion(null)}>
          <Paper text={data.versions.find((v) => v.version === showVersion)?.body || ''} />
        </Modal>
      )}
      {dialog === 'submit' && <SubmitDialog members={members} onClose={() => setDialog(null)} onSend={async (ids) => { if (await act('submit_contract', { p_approvers: ids }, 'Sent for approval', ids.length ? 'Approvers are asked in order' : 'Any owner or admin can approve')) setDialog(null); }} />}
      {dialog === 'details' && <DetailsDialog contract={c} members={members} onClose={() => setDialog(null)} onSaved={load} />}
      {dialog === 'link' && <LinkSignature onClose={() => setDialog(null)} onPick={async (requestId) => { setDialog(null); await status('link_signature', { sign_request_id: requestId }, 'Signing request linked'); }} />}
      {dialog === 'paper' && <DateDialog title="Signed on paper" button="Mark signed" line="Upload the signed copy to Documents so it is kept with your files." onClose={() => setDialog(null)} onSave={(date) => { setDialog(null); status('signed', { date }, 'Marked signed'); }} />}
      {dialog === 'end' && <DateDialog title="End this contract" button="End contract" withNote line="It stops renewing and its alerts stop." onClose={() => setDialog(null)} onSave={(date, n) => { setDialog(null); status('terminate', { date, note: n }, 'Contract ended'); }} />}
      {dialog === 'obligation' && <ObligationDialog contractId={c.id} members={members} onClose={() => setDialog(null)} onSaved={load} />}
    </div>
  );
}

function SubmitDialog({ members, onClose, onSend }: { members: Clm['members']; onClose: () => void; onSend: (ids: string[]) => void }) {
  const [ids, setIds] = useState<string[]>([]);
  return (
    <Modal title="Send for approval" onClose={onClose}>
      <form onSubmit={(e) => { e.preventDefault(); onSend(ids); }}>
        <p className="muted small">Pick who approves, in order. Leave everyone unticked and any owner or admin can approve it.</p>
        <div className={r.stack}>
          {members.map((m) => (
            <label key={m.id} className={r.check}>
              <input type="checkbox" checked={ids.includes(m.id)} onChange={() => setIds(ids.includes(m.id) ? ids.filter((x) => x !== m.id) : [...ids, m.id])} />
              {m.name} <span className="muted small">{m.role}</span>{ids.includes(m.id) && <span className="badge new">{ids.indexOf(m.id) + 1}</span>}
            </label>
          ))}
        </div>
        <div className="form-actions"><button className="primary">Send for approval</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function DetailsDialog({ contract, members, onClose, onSaved }: { contract: any; members: Clm['members']; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    title: contract.title, start_date: contract.start_date || '', end_date: contract.end_date || '', value: contract.value ?? '', currency: contract.currency || '',
    notice_days: contract.notice_days, auto_renew: contract.auto_renew, renewal_months: contract.renewal_months, alert_days: contract.alert_days, owner_id: contract.owner_id || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: any) => setForm((f) => ({ ...f, [k]: v }));
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      await rpc('revenue', 'save_contract', { p_id: contract.id, p_data: { ...contract, ...form } });
      toast.success('Details saved');
      await onSaved();
      onClose();
    } catch (err) { setError(errorText(err)); }
  }); };
  return (
    <Modal title="Contract details" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          {contract.status === 'draft' && <label>Title<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} /></label>}
          <label>Starts<input type="date" value={form.start_date} onChange={(e) => set('start_date', e.target.value)} /></label>
          <label>Ends<input type="date" value={form.end_date} onChange={(e) => set('end_date', e.target.value)} /></label>
          <label>Value<input type="number" min="0" step="0.01" value={form.value} onChange={(e) => set('value', e.target.value)} /></label>
          <label>Notice period (days)<input type="number" min="0" max="730" value={form.notice_days} onChange={(e) => set('notice_days', e.target.value)} /></label>
          <label>Renews for (months)<input type="number" min="1" max="120" value={form.renewal_months} onChange={(e) => set('renewal_months', e.target.value)} /></label>
          <label>Alert this many days before<input type="number" min="1" max="365" value={form.alert_days} onChange={(e) => set('alert_days', e.target.value)} /></label>
          <label>Owner
            <select value={form.owner_id} onChange={(e) => set('owner_id', e.target.value)}>
              {members.map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}
            </select>
          </label>
        </div>
        <label className={r.check}><input type="checkbox" checked={form.auto_renew} onChange={(e) => set('auto_renew', e.target.checked)} /> Renews on its own unless notice is given</label>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function LinkSignature({ onClose, onPick }: { onClose: () => void; onPick: (id: string) => void }) {
  const [list, setList] = useState<any[] | null>(null);
  const [choice, setChoice] = useState('');
  useEffect(() => {
    rows('docs', 'sign_requests', (q) => q.in('status', ['draft', 'sent', 'completed']).order('created_at', { ascending: false }).limit(100))
      .then(setList).catch(() => setList([]));
  }, []);
  return (
    <Modal title="Link a signing request" onClose={onClose}>
      {list === null ? <SkeletonText lines={2} /> : list.length === 0 ? <p className="muted">No signing requests yet. Use Send for e-signature to start one.</p> : (
        <form onSubmit={(e) => { e.preventDefault(); if (choice) onPick(choice); }}>
          <label>Signing request
            <select required value={choice} onChange={(e) => setChoice(e.target.value)}>
              <option value="">Choose one</option>
              {list.map((s) => <option key={s.id} value={s.id}>{s.title} ({s.status})</option>)}
            </select>
          </label>
          <div className="form-actions"><button className="primary">Link</button><button type="button" onClick={onClose}>Cancel</button></div>
        </form>
      )}
    </Modal>
  );
}

function DateDialog({ title, button, line, withNote, onClose, onSave }: { title: string; button: string; line: string; withNote?: boolean; onClose: () => void; onSave: (date: string, note: string) => void }) {
  const [date, setDate] = useState(today());
  const [note, setNote] = useState('');
  return (
    <Modal title={title} onClose={onClose}>
      <form onSubmit={(e) => { e.preventDefault(); onSave(date, note); }}>
        <label>Date<input required type="date" value={date} onChange={(e) => setDate(e.target.value)} /></label>
        {withNote && <label>Why (optional)<input maxLength={1000} value={note} onChange={(e) => setNote(e.target.value)} /></label>}
        <p className="muted small">{line}</p>
        <div className="form-actions"><button className="primary">{button}</button>
<button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function ObligationDialog({ contractId, members, onClose, onSaved }: { contractId: string; members: Clm['members']; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ title: '', party: 'us', owner_id: '', due_date: today(), repeat: 'none', notes: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: any) => setForm((f) => ({ ...f, [k]: v }));
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      await rpc('revenue', 'save_contract_obligation', { p_id: null, p_data: { ...form, contract_id: contractId } });
      toast.success('Obligation added', { detail: form.title });
      await onSaved();
      onClose();
    } catch (err) { setError(errorText(err)); }
  }); };
  return (
    <Modal title="Add an obligation" onClose={onClose}>
      <form onSubmit={submit}>
        <label>What has to be done<input required maxLength={300} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="Send the quarterly service report" /></label>
        <div className="form-grid">
          <label>Who owes it
            <select value={form.party} onChange={(e) => set('party', e.target.value)}><option value="us">We do</option><option value="them">They do</option></select>
          </label>
          <label>Due<input required type="date" value={form.due_date} onChange={(e) => set('due_date', e.target.value)} /></label>
          <label>Repeats
            <select value={form.repeat} onChange={(e) => set('repeat', e.target.value)}>{Object.entries(REPEAT).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select>
          </label>
          <label>Owner
            <select value={form.owner_id} onChange={(e) => set('owner_id', e.target.value)}>
              <option value="">The contract owner</option>
              {members.map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}
            </select>
          </label>
        </div>
        <label>Notes<textarea rows={2} maxLength={1000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy}>Add</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
