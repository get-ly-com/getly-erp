import Link from 'next/link';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';

// Approve Anywhere (migration 5312): the page the approval email links to. One bill, two big buttons.
// Signing in is still required, and the decision goes through accounting.ap_decide_bill with all its checks.

export default function ApproveBill() {
  return <AppShell><ApproveBillPage /></AppShell>;
}

type Card = {
  bill_id: string; bill_number: string; vendor_ref: string | null; bill_date: string; due_date: string | null;
  amount: number; currency: string; notes: string | null; vendor: string; company: string;
  lines: { description: string | null; amount: string }[];
  approval_status: 'pending' | 'approved' | 'rejected' | 'none'; match_status: string | null; match_problem: string | null;
  overridden: boolean; own_bill: boolean; can_decide: boolean;
};

const UUID = /^[0-9a-f-]{36}$/i;
const amountOf = (v: number | string, c: string) => { try { return money(Number(v), c); } catch { return `${v} ${c}`; } };

function ApproveBillPage() {
  const router = useRouter();
  const id = typeof router.query.id === 'string' ? router.query.id : '';
  const linkTenant = typeof router.query.c === 'string' && UUID.test(router.query.c) ? router.query.c : '';
  const [card, setCard] = useState<Card | null>(null);
  const [tenant, setTenant] = useState('');
  const [error, setError] = useState('');
  const [comment, setComment] = useState('');
  const [busy, setBusy] = useState(false);

  const load = useCallback(async () => {
    if (!router.isReady || !UUID.test(id)) return;
    try {
      const t = linkTenant || await currentTenantId();
      setTenant(t);
      setCard(await rpc<Card>('accounting', 'ap_approve_card', { p_tenant: t, p_bill: id }, false));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [router.isReady, id, linkTenant]);
  useEffect(() => { load(); }, [load]);

  const decide = async (approve: boolean) => {
    if (!approve && !comment.trim()) { setError('Say why you are rejecting this bill.'); return; }
    setBusy(true);
    try {
      await rpc('accounting', 'ap_decide_bill', { p_tenant: tenant, p_bill: id, p_approve: approve, p_comment: comment.trim() || null }, false);
      toast.success(approve ? 'Bill approved' : 'Bill rejected');
      await load();
    } catch (err: any) { setError(err.message); }
    finally { setBusy(false); }
  };

  if (router.isReady && !UUID.test(id)) return <ErrorNotice title="This link is not complete" message="Open the link from the email again." />;
  if (error && !card) return <ErrorNotice title="This bill didn’t load" message={error} onRetry={load} />;
  if (!card) return <Skeleton />;

  const done = card.approval_status === 'approved' || card.approval_status === 'rejected';
  return (
    <div className="stack" style={{ maxWidth: 560, margin: '0 auto' }}>
      <span className="muted">{card.company}</span>
      <h1 style={{ margin: 0 }}>Bill {card.bill_number} from {card.vendor}</h1>
      <strong style={{ fontSize: 32 }}>{amountOf(card.amount, card.currency)}</strong>
      <p className="muted" style={{ margin: 0 }}>
        Dated {formatDate(card.bill_date)}{card.due_date ? ` · due ${formatDate(card.due_date)}` : ''}{card.vendor_ref ? ` · supplier ref ${card.vendor_ref}` : ''}
      </p>

      {card.lines.length > 0 && (
        <ul className="card" style={{ margin: 0 }}>
          {card.lines.map((l, i) => <li key={i}>{l.description || 'Line'}: {amountOf(l.amount, card.currency)}</li>)}
        </ul>
      )}
      {card.match_status === 'exceptions' && !card.overridden && (
        <p className="notice">This bill doesn’t match its purchase order: {card.match_problem}. An owner or admin must accept the difference before it can be approved.</p>
      )}
      {error && <p className="notice" role="alert">{error}</p>}

      {done ? (
        <p className="notice">This bill was already {card.approval_status}.</p>
      ) : card.approval_status === 'none' ? (
        <p className="notice">This bill doesn’t need approval.</p>
      ) : card.own_bill ? (
        <p className="notice">You created this bill, so someone else must approve it.</p>
      ) : !card.can_decide ? (
        <p className="notice">You are not an approver for this bill.</p>
      ) : (
        <>
          <label>Comment (needed to reject)
            <textarea rows={2} maxLength={500} value={comment} onChange={(e) => setComment(e.target.value)} />
          </label>
          <div className="row" style={{ gap: 12 }}>
            <button type="button" className="primary" style={{ flex: 1, minHeight: 48 }} disabled={busy} onClick={() => decide(true)}>Approve</button>
            <button type="button" className="danger" style={{ flex: 1, minHeight: 48 }} disabled={busy} onClick={() => decide(false)}>Reject</button>
          </div>
        </>
      )}
      <Link href="/dashboard/accounting/bill-approvals">All bills waiting for approval</Link>
    </div>
  );
}
