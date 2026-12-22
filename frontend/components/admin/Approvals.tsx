import { useRouter } from 'next/router';
import { useCallback, useEffect, useRef, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { errorText } from '@/components/admin/AdminKit';
import PlatformAskModal from '@/components/admin/PlatformAskModal';
import { rememberCompany } from '@/lib/api';
import { Approval, ApprovalAction, ApprovalsResult, KIND_LABEL, actionsFor, approvalPage, approvalsApi, relTime, whatHappens } from '@/lib/platformApprovals';
import type { Env } from '@/lib/platformAdmin';
import useSubmit from '@/lib/useSubmit';
import s from './Approvals.module.css';

// One list of everything waiting for a decision. Every button calls the source's own function, so its rules stay in
// force (a change must be ready, the company must approve a look inside, AI agents keep their stops).
export default function Approvals({ env }: { env: Env }) {
  const router = useRouter();
  const [d, setD] = useState<ApprovalsResult | null>(null);
  const [error, setError] = useState('');
  const [reject, setReject] = useState<Approval | null>(null);
  const seq = useRef(0);
  const { busy, run } = useSubmit();

  const load = useCallback(() => {
    const mine = ++seq.current;
    setError('');
    return approvalsApi.list(env, 100)
      .then((r) => { if (mine === seq.current) setD(r); })
      .catch((err: unknown) => { if (mine === seq.current) setError(errorText(err)); });
  }, [env]);
  useEffect(() => { setD(null); load(); }, [load]);

  const act = (fn: () => Promise<unknown>, done: string) => run(async () => {
    try { await fn(); toast.success(done); await load(); } catch (err: unknown) { toast.error(errorText(err)); }
  });

  const doAction = async (a: Approval, action: ApprovalAction) => {
    if (action === 'open') {
      const page = approvalPage(a);
      if (page) router.push(page);
      return;
    }
    if (action === 'reject') return setReject(a);
    if (action === 'cancel') {
      if (!(await confirmDialog(`Cancel your access request for ${String(a.detail.company || 'this company')}?`, { confirmLabel: 'Cancel request' }))) return;
      return act(() => approvalsApi.supportCancel(a.id), 'Request cancelled');
    }
    if (action === 'begin') {
      if (!(await confirmDialog(`Open the read-only view of ${String(a.detail.company || 'this company')} now? The timer starts and the company can see it happened.`, { confirmLabel: 'Look inside' }))) return;
      // Same as on the Companies tab: start the view, switch into the company, open its Today page
      return run(async () => {
        try {
          await approvalsApi.supportBegin(a.id);
          const tenant = a.evidence.tenant;
          if (tenant) { rememberCompany(tenant); window.location.href = '/dashboard/today'; } else { toast.success('Read-only view started'); await load(); }
        } catch (err: unknown) { toast.error(errorText(err)); }
      });
    }
    // approve
    if (a.kind === 'eng_change') {
      if (!(await confirmDialog(`Approve ${String(a.evidence.ref || 'this change')} for release?`, { confirmLabel: 'Approve change' }))) return;
      return act(() => approvalsApi.engApprove(a.id), 'Change approved');
    }
    if (a.kind === 'agent_approval') {
      if (!(await confirmDialog(`Approve “${a.title}”? The AI agent then does it. Its safety stops still apply.`, { confirmLabel: 'Approve' }))) return;
      return act(() => approvalsApi.agentDecide(a.id, true), 'Approved');
    }
    if (a.kind === 'lifecycle_draft') return act(() => approvalsApi.draftDecide(a.id, true), 'Draft approved');
  };

  const submitReject = async (a: Approval, note: string) => {
    if (a.kind === 'eng_change') await approvalsApi.engCancel(a.id);
    else if (a.kind === 'agent_approval') await approvalsApi.agentDecide(a.id, false, note);
    else if (a.kind === 'lifecycle_draft') await approvalsApi.draftDecide(a.id, false, note);
    setReject(null);
    toast.success(a.kind === 'eng_change' ? 'Change cancelled' : a.kind === 'agent_approval' ? 'Rejected' : 'Draft rejected');
    await load();
  };

  const mine = d?.items.filter((i) => i.waiting_on === 'admin') || [];
  const theirs = d?.items.filter((i) => i.waiting_on === 'company') || [];

  return (
    <div className="stack">
      <p style={{ margin: 0 }}>
        {!d ? 'Checking what is waiting…' : d.waiting_on_you === 0 ? 'Nothing is waiting for you.' : `${d.waiting_on_you} ${d.waiting_on_you === 1 ? 'thing is' : 'things are'} waiting for you.`}
        {d && d.waiting_on_company > 0 && <span className="muted"> {d.waiting_on_company} more waiting on companies.</span>}
      </p>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {d && (d.sources_unavailable?.length || 0) > 0 && (
        <p role="note" className="small" style={{ margin: 0 }}>Couldn’t read {d.sources_unavailable?.join(' and ')} right now, so they are missing from this list.</p>
      )}
      {!d && !error && <SkeletonTable rows={4} />}
      {d && (
        <div className="card">
          <h2 style={{ marginTop: 0 }}>Waiting for you</h2>
          {mine.length === 0
            ? <EmptyState compact icon="inbox" tone="done" title="All clear" line="Software changes to approve, quotes to close, approved looks inside a company and AI agent requests appear here." />
            : mine.map((a) => <Item key={`${a.kind}-${a.id}`} a={a} busy={busy} onAction={doAction} />)}
        </div>
      )}
      {d && theirs.length > 0 && (
        <div className="card">
          <h2 style={{ marginTop: 0 }}>Waiting on companies</h2>
          <p className="muted small">Only each company’s owners and admins can decide these.</p>
          {theirs.map((a) => <Item key={`${a.kind}-${a.id}`} a={a} busy={busy} onAction={doAction} />)}
        </div>
      )}
      {reject && (
        <PlatformAskModal
          title={reject.kind === 'eng_change' ? `Cancel ${String(reject.evidence.ref || 'this change')}?` : `Reject “${reject.title}”?`}
          line={reject.kind === 'eng_change' ? 'The change is cancelled. Its history is kept.' : 'The request is closed and nothing is carried out.'}
          confirm={reject.kind === 'eng_change' ? 'Cancel change' : 'Reject'} danger
          fields={reject.kind === 'eng_change' ? [] : [{ key: 'note', label: 'Why? (optional)', help: 'Kept with the decision.' }]}
          onSubmit={(v) => submitReject(reject, v.note || '')} onClose={() => setReject(null)} />
      )}
    </div>
  );
}

const ACTION_LABEL: Record<ApprovalAction, string> = { approve: 'Approve', reject: 'Reject', begin: 'Look inside', cancel: 'Cancel request', open: 'Open' };

function Item({ a, busy, onAction }: { a: Approval; busy: boolean; onAction: (a: Approval, action: ApprovalAction) => void }) {
  const actions = actionsFor(a).filter((k) => k !== 'open' || approvalPage(a));
  return (
    <div className={s.item}>
      <div className={s.head}>
        <span className="badge">{KIND_LABEL[a.kind]}</span>
        {a.env === 'test' && <span className="badge pending">test</span>}
        <strong style={{ overflowWrap: 'anywhere' }}>{a.title}</strong>
      </div>
      <p className="small" style={{ margin: 0 }}>{whatHappens(a)}</p>
      <p className="muted small" style={{ margin: 0 }}>
        Asked by {a.asked_by} {relTime(a.asked_at)}{a.expires_at && ` · expires ${relTime(a.expires_at)}`}
      </p>
      {actions.length > 0 && (
        <div className={s.actions}>
          {actions.map((k, i) => (
            <button key={k} type="button" className={i === 0 && k !== 'open' && k !== 'cancel' ? 'small primary' : k === 'reject' ? 'small ghost danger' : 'small ghost'}
              disabled={busy} onClick={() => onAction(a, k)}>
              {ACTION_LABEL[k]}<span className="sr-only">: {a.title}</span>
            </button>
          ))}
        </div>
      )}
    </div>
  );
}
