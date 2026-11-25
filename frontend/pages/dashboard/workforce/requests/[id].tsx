import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { Avatar } from '@/components/ProjectForms';
import { SkeletonPage } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import {
  CopyLink, Pill, REQUEST_STATUS, ReasonModal, RequestForm, STAGES, Skills, nameOf, perUnit, portalUrl, useLookups
} from '@/components/WorkforceKit';
import WorkforceNav from '@/components/WorkforceNav';
import { formatDate, money, queryId } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import ErrorNotice from '@/components/ErrorNotice';
import s from '@/styles/workforce.module.css';

export default function RequestPage() {
  return <AppShell><RequestApp /></AppShell>;
}

const SOURCING = ['approved', 'sourcing'];

function RequestApp() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const account = useAccount();
  const canEdit = account?.canEdit;
  const isManager = account?.isManager;
  const { costCenters, departments, vendors } = useLookups();
  const [request, setRequest] = useState<any>(null);
  const [candidates, setCandidates] = useState<any[]>([]);
  const [invites, setInvites] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [missing, setMissing] = useState(false);
  const [editing, setEditing] = useState(false);
  const [deciding, setDeciding] = useState<'approve' | 'reject' | null>(null);
  const [cancelling, setCancelling] = useState(false);
  const [inviting, setInviting] = useState(false);
  const [hiring, setHiring] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    if (!id) return;
    try {
      const [found, people, links] = await Promise.all([
        rows('workforce', 'job_requests', (q) => q.eq('id', id)),
        rows('workforce', 'candidates', (q) => q.eq('request_id', id).order('submitted_at')),
        rows('workforce', 'request_invites', (q) => q.eq('request_id', id).order('created_at'))
      ]);
      if (!found[0]) setMissing(true);
      setRequest(found[0] || null);
      setCandidates(people);
      setInvites(links);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, [id]);

  const byStage = useMemo(() => {
    const groups: Record<string, any[]> = {};
    for (const stage of STAGES) groups[stage.key] = [];
    for (const row of candidates) (groups[row.status] ||= []).push(row);
    return groups;
  }, [candidates]);

  const mark = (candidate: any, status: string) => run(async () => {
    try {
      await rpc('workforce', 'mark_candidate', { p_candidate: candidate.id, p_status: status });
      const words: Record<string, string> = { shortlisted: 'Shortlisted', declined: 'Declined', submitted: 'Moved back to new' };
      toast.success(words[status] || 'Saved', { detail: candidate.full_name });
      await load();
    } catch (err: any) {
      toast.error('Could not move the candidate', { detail: err.message });
    }
  });

  const closeLink = (invite: any) => run(async () => {
    try {
      await rpc('workforce', 'close_invite', { p_invite: invite.id });
      toast.success('Link closed', { detail: `${invite.label} can no longer put people forward` });
      await load();
    } catch (err: any) {
      toast.error('Could not close the link', { detail: err.message });
    }
  });

  if (missing) {
    return (
      <div className="stack">
        <WorkforceNav />
        <div className="card"><EmptyState icon="search" title="Request not found" line="It may have been removed, or you may not have access to it." action={{ label: 'All job requests', href: '/dashboard/workforce/requests' }} /></div>
      </div>
    );
  }
  if (!request) return <div className="stack"><WorkforceNav />{error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonPage />}</div>;

  const open = SOURCING.includes(request.status);
  const closed = ['filled', 'cancelled'].includes(request.status);
  const editable = ['submitted', 'rejected'].includes(request.status);
  const overRate = (rate: any) => request.max_rate && Number(rate) > Number(request.max_rate);
  const candidateCount = (inviteId: string) => candidates.filter((row) => row.invite_id === inviteId).length;

  return (
    <div className="stack">
      <WorkforceNav />
      <div className={s.hero}>
        <div className={s.heroTop}>
          <div style={{ minWidth: 0 }}>
            <div className={s.crumbs}><Link href="/dashboard/workforce/requests">Job requests</Link><span aria-hidden="true">/</span><span>{request.request_number}</span></div>
            <h1 className={s.heroTitle}>{request.role}</h1>
            <div className={s.facts}>
              <Pill map={REQUEST_STATUS} status={request.status} />
              <span><Icon name="scheduler" size={14} /> {formatDate(request.start_date)} – {formatDate(request.end_date)}</span>
              <span>Budget <strong>{money(request.budget, request.currency)}</strong></span>
              {request.max_rate && <span>Up to <strong>{money(request.max_rate, request.currency)}{perUnit(request.unit)}</strong></span>}
              {!request.max_rate && <span>Paid by the {request.unit}</span>}
              {request.cost_center_id && <span>{nameOf(costCenters, request.cost_center_id)}</span>}
              {request.department_id && <span>{nameOf(departments, request.department_id)}</span>}
              {request.project && <span>{request.project}</span>}
            </div>
          </div>
          <div className={s.heroActions}>
            {isManager && request.status === 'submitted' && (
              <>
                <button type="button" onClick={() => setDeciding('reject')}>Send back</button>
                <button type="button" className="primary" onClick={() => setDeciding('approve')}><Icon name="check" size={16} /> Approve</button>
              </>
            )}
            {canEdit && open && <button type="button" className="primary" onClick={() => setInviting(true)}><Icon name="external" size={16} /> Send to an agency</button>}
            {canEdit && editable && <button type="button" onClick={() => setEditing(true)}>Edit</button>}
            {canEdit && !closed && <button type="button" className="danger" onClick={() => setCancelling(true)}>Cancel request</button>}
            {request.status === 'filled' && request.engagement_id && (
              <Link href={`/dashboard/workforce/engagements/${request.engagement_id}`} className="button primary">Open the engagement</Link>
            )}
          </div>
        </div>

        {request.status === 'submitted' && (
          <div className={`${s.note} ${s.noteWarn}`}><Icon name="clock" size={16} /><span>Waiting for an owner or admin to approve. Agencies can be asked once it is approved.</span></div>
        )}
        {request.status === 'rejected' && (
          <div className={`${s.note} ${s.noteBad}`}><Icon name="warn" size={16} /><span><strong>Sent back:</strong> {request.decision_note || 'No reason given.'} Edit the request to send it again.</span></div>
        )}
        {request.status !== 'rejected' && request.decision_note && (
          <div className={s.note}><Icon name="info" size={16} /><span><strong>Approval note:</strong> {request.decision_note}</span></div>
        )}
      </div>

      <ErrorNotice message={error} onRetry={() => window.location.reload()} />

      {(request.description || request.skills?.length > 0) && (
        <section className="card stack" aria-label="About the role">
          {request.description && <p className={s.prose}>{request.description}</p>}
          {request.skills?.length > 0 && <Skills skills={request.skills} max={30} />}
        </section>
      )}

      <section className={s.section} aria-labelledby="wf-pipeline">
        <div className={s.sectionHead}>
          <h2 id="wf-pipeline">Candidates</h2>
          <span className="muted">{candidates.length} put forward{request.max_rate ? ` · top rate ${money(request.max_rate, request.currency)}${perUnit(request.unit)}` : ''}</span>
        </div>
        {candidates.length === 0 ? (
          <div className="card">
            {open ? (
              <EmptyState icon="team" title="No candidates yet" line="Send this request to an agency. They get a private link where they put people forward, and each one lands here."
                action={canEdit ? { label: 'Send to an agency', onClick: () => setInviting(true) } : undefined} />
            ) : request.status === 'submitted' || request.status === 'rejected' ? (
              <EmptyState icon="clock" title="Candidates come after approval" line="Once the request is approved, send it to agencies and their candidates appear on this board." />
            ) : (
              <EmptyState compact icon="inbox" title="No candidates" line="This request is closed." />
            )}
          </div>
        ) : (
          <div className={s.board}>
            {STAGES.map((stage) => (
              <div key={stage.key} className={s.column} style={{ ['--tone' as any]: stage.tone }} aria-label={`${stage.label} candidates`}>
                <div className={s.columnHead}>
                  <span className={s.stagePill}>{stage.label}</span>
                  <span className={s.count}>{byStage[stage.key]?.length || 0}</span>
                </div>
                {(byStage[stage.key] || []).length === 0 ? <div className={s.emptyColumn}>No one here</div> : byStage[stage.key].map((row) => (
                  <article key={row.id} className={`${s.candidate} ${row.status === 'selected' ? s.isPick : ''}`}>
                    <div className={s.candidateTop}>
                      <Avatar name={row.full_name} size={30} />
                      <div className={s.name}>
                        <span className={s.candidateName}>{row.full_name}</span>
                        <span className={s.sub}>{invites.find((inv) => inv.id === row.invite_id)?.label || 'Agency'}</span>
                      </div>
                    </div>
                    <div className={s.candidateMeta}>
                      <span className={overRate(row.rate) ? s.overRate : ''} title={overRate(row.rate) ? 'Above the top rate' : undefined}>
                        <Icon name="money" size={12} /> {money(row.rate, request.currency)}{perUnit(request.unit)}
                      </span>
                      {row.available_from && <span><Icon name="scheduler" size={12} /> From {formatDate(row.available_from)}</span>}
                      {row.email && <span>{row.email}</span>}
                    </div>
                    {row.summary && <p className={s.summary}>{row.summary}</p>}
                    {row.cv_url && /^https?:\/\//i.test(row.cv_url) && (
                      <a href={row.cv_url} target="_blank" rel="noopener noreferrer" style={{ fontSize: 'var(--text-sm)' }}>Open CV <Icon name="external" size={12} /></a>
                    )}
                    {canEdit && open && row.status !== 'selected' && (
                      <div className={s.cardActions}>
                        {row.status === 'submitted' && <button type="button" disabled={busy} onClick={() => mark(row, 'shortlisted')}>Shortlist</button>}
                        {row.status === 'declined' && <button type="button" disabled={busy} onClick={() => mark(row, 'shortlisted')}>Shortlist again</button>}
                        {row.status !== 'declined' && <button type="button" className="primary" disabled={busy} onClick={() => setHiring(row)}>Hire</button>}
                        {row.status !== 'declined' && <button type="button" disabled={busy} onClick={() => mark(row, 'declined')}>Decline</button>}
                      </div>
                    )}
                  </article>
                ))}
              </div>
            ))}
          </div>
        )}
      </section>

      {(invites.length > 0 || open) && (
        <section className={s.section} aria-labelledby="wf-links">
          <div className={s.sectionHead}>
            <h2 id="wf-links">Agency links</h2>
            {canEdit && open && <button type="button" onClick={() => setInviting(true)}><Icon name="plus" size={16} /> New link</button>}
          </div>
          {invites.length === 0 ? (
            <div className="card"><EmptyState compact icon="external" title="Not sent to anyone yet" line="Each agency gets its own private link, so you can see who sent whom." /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Sent to</th><th>Made</th><th>Candidates</th><th>Link</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {invites.map((row) => (
                    <tr key={row.id}>
                      <td className="wrap"><strong>{row.label}</strong>{row.vendor_id && nameOf(vendors, row.vendor_id) && nameOf(vendors, row.vendor_id) !== row.label && <div className="muted">{nameOf(vendors, row.vendor_id)}</div>}</td>
                      <td>{formatDate(row.created_at)}</td>
                      <td className="num">{candidateCount(row.id)}</td>
                      <td style={{ minWidth: 220 }}>{row.is_open ? <CopyLink url={portalUrl(row.token)} label={`Link for ${row.label}`} /> : <span className="badge closed">Closed</span>}</td>
                      <td><div className="row-actions">{canEdit && row.is_open && <button type="button" disabled={busy} onClick={() => closeLink(row)}>Close</button>}</div></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </section>
      )}

      {editing && <RequestForm request={request} onClose={() => setEditing(false)} onSaved={load} />}
      {deciding && (
        <ReasonModal
          title={deciding === 'approve' ? `Approve ${request.role}` : `Send back ${request.role}`}
          line={deciding === 'approve' ? `This lets the team spend up to ${money(request.budget, request.currency)} on this role.` : 'The person who asked sees your note and can change the request.'}
          label={deciding === 'approve' ? 'Note for the requester' : 'What needs to change'}
          required={deciding === 'reject'}
          confirmLabel={deciding === 'approve' ? 'Approve' : 'Send back'}
          onClose={() => setDeciding(null)}
          onConfirm={async (note) => {
            await rpc('workforce', 'decide_request', { p_request: request.id, p_approve: deciding === 'approve', p_note: note || null });
            toast.success(deciding === 'approve' ? 'Request approved' : 'Request sent back', { detail: deciding === 'approve' ? 'You can now send it to agencies' : request.role });
            await load();
          }}
        />
      )}
      {cancelling && <CancelModal request={request} onClose={() => setCancelling(false)} onDone={load} />}
      {inviting && <InviteModal request={request} vendors={vendors} onClose={() => setInviting(false)} onDone={load} />}
      {hiring && <HireModal request={request} candidate={hiring} onClose={() => setHiring(null)} onDone={(engagement) => router.push(`/dashboard/workforce/engagements/${engagement}`)} />}
    </div>
  );
}

function CancelModal({ request, onClose, onDone }: { request: any; onClose: () => void; onDone: () => void }) {
  const { busy, run } = useSubmit();
  const [error, setError] = useState('');
  const cancel = () => run(async () => {
    try {
      await rpc('workforce', 'cancel_request', { p_request: request.id });
      toast.success('Request cancelled', { detail: `${request.request_number} ${request.role}` });
      await onDone();
      onClose();
    } catch (err: any) {
      setError(err.message);
    }
  });
  return (
    <Modal title="Cancel this request?" onClose={onClose}>
      <p className="muted" style={{ marginTop: 0 }}>Agency links stop working and no one new can be put forward. This can't be undone, but you can make a new request.</p>
      <ErrorNotice message={error} />
      <div className="form-actions">
        <button type="button" className="danger" disabled={busy} onClick={cancel}>Cancel request</button>
        <button type="button" onClick={onClose}>Keep it</button>
      </div>
    </Modal>
  );
}

function InviteModal({ request, vendors, onClose, onDone }: { request: any; vendors: any[]; onClose: () => void; onDone: () => void }) {
  const [vendor, setVendor] = useState('');
  const [label, setLabel] = useState('');
  const [made, setMade] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const invite = await rpc('workforce', 'add_invite', { p_request: request.id, p_vendor: vendor || null, p_label: label.trim() || null });
        setMade(invite);
        toast.success('Agency link ready', { detail: `Send it to ${invite.label}` });
        await onDone();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="Send to an agency" onClose={onClose}>
      {made ? (
        <div className="stack">
          <p style={{ margin: 0 }}>Send this link to <strong>{made.label}</strong>. They can see the role and put people forward. Nothing else in your account is shared.</p>
          <CopyLink url={portalUrl(made.token)} label="Agency link" />
          <div className="form-actions"><button type="button" className="primary" onClick={onClose}>Done</button></div>
        </div>
      ) : (
        <form onSubmit={submit}>
          <div className="form-grid">
            <label style={{ gridColumn: '1 / -1' }}>Agency
              <select value={vendor} onChange={(e) => setVendor(e.target.value)}>
                <option value="">Not in Accounting yet (shared link)</option>
                {vendors.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
              </select>
            </label>
            <label style={{ gridColumn: '1 / -1' }}>Name on the link <span className="muted">(optional)</span>
              <input maxLength={150} placeholder={vendor ? 'Defaults to the agency name' : 'e.g. Job board, Referral'} value={label} onChange={(e) => setLabel(e.target.value)} />
            </label>
          </div>
          <p className="muted">You get a private link to copy and send yourself. Close it at any time.</p>
          <ErrorNotice message={error} />
          <div className="form-actions">
            <button disabled={busy} className="primary">Make link</button>
            <button type="button" onClick={onClose}>Cancel</button>
          </div>
        </form>
      )}
    </Modal>
  );
}

function HireModal({ request, candidate, onClose, onDone }: { request: any; candidate: any; onClose: () => void; onDone: (engagement: string) => void }) {
  const [contractors, setContractors] = useState<any[]>([]);
  const [existing, setExisting] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    rows('workforce', 'contractors', (q) => q.order('full_name')).then(setContractors).catch(() => setContractors([]));
  }, []);

  // Someone already on the books with the same name is offered first
  useEffect(() => {
    const match = contractors.find((row) => row.full_name.trim().toLowerCase() === candidate.full_name.trim().toLowerCase());
    if (match) setExisting(match.id);
  }, [contractors]);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result = await rpc('workforce', 'select_candidate', { p_candidate: candidate.id, p_data: { contractor_id: existing || null } });
        toast.success(`${candidate.full_name} is hired`, { detail: 'The engagement is planned. Finish onboarding before they start.' });
        onDone(result.engagement_id);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={`Hire ${candidate.full_name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted" style={{ marginTop: 0 }}>
          This fills {request.request_number}. It sets up a planned engagement at {money(candidate.rate, request.currency)}{perUnit(request.unit)}, saves the rate on their rate card,
          and declines everyone else on this request.
        </p>
        <label>Contractor record
          <select value={existing} onChange={(e) => setExisting(e.target.value)}>
            <option value="">Add {candidate.full_name} as a new contractor</option>
            {contractors.map((row) => <option key={row.id} value={row.id}>Use {row.full_name}</option>)}
          </select>
        </label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} className="primary">Hire</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
