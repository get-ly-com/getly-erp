import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Icon from '@/components/Icon';
import EmptyState from '@/components/EmptyState';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { money, formatDate } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/partners.module.css';

export default function Affiliates() {
  return <AppShell><AffiliatesApp /></AppShell>;
}

interface Affiliate {
  id: string;
  name: string;
  email: string;
  status: 'pending' | 'active' | 'suspended' | 'rejected';
  commission_rate: number;
  tier: string;
  applied_at: string;
  approved_at?: string;
  earned: number;
  paid: number;
  num_links: number;
  total_clicks: number;
}

function AffiliatesApp() {
  const [affiliates, setAffiliates] = useState<Affiliate[] | null>(null);
  const [error, setError] = useState('');
  const [approveModal, setApproveModal] = useState<{ id: string; name: string } | null>(null);
  const [rejectModal, setRejectModal] = useState<{ id: string; name: string } | null>(null);
  const [commissionRate, setCommissionRate] = useState('10');
  const [rejectReason, setRejectReason] = useState('');
  const { busy, run: once } = useSubmit();

  const load = async () => {
    try {
      const res = await fetch('/api/market/affiliates', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ action: 'list' }),
      });
      if (!res.ok) throw new Error('Failed to load affiliates');
      setAffiliates(await res.json());
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const approve = () =>
    once(async () => {
      if (!approveModal) return;
      const res = await fetch('/api/market/affiliates', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          action: 'approve',
          affiliate_id: approveModal.id,
          commission_rate: parseFloat(commissionRate),
        }),
      });
      if (!res.ok) throw new Error('Failed to approve');
      toast.success(`${approveModal.name} approved at ${commissionRate}%`);
      setApproveModal(null);
      setCommissionRate('10');
      await load();
    });

  const reject = () =>
    once(async () => {
      if (!rejectModal) return;
      const res = await fetch('/api/market/affiliates', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          action: 'reject',
          affiliate_id: rejectModal.id,
          reason: rejectReason || null,
        }),
      });
      if (!res.ok) throw new Error('Failed to reject');
      toast.success(`${rejectModal.name} rejected`);
      setRejectModal(null);
      setRejectReason('');
      await load();
    });

  if (!affiliates) {
    return error ? (
      <div className="stack">
        <div className="page-head">
          <div>
            <h1>Affiliate Program</h1>
          </div>
        </div>
        <ErrorNotice title="Affiliates didn't load" message={error} onRetry={load} />
      </div>
    ) : (
      <div className="stack" role="status" aria-label="Loading affiliates">
        <Skeleton width={280} height={28} />
        <SkeletonStats count={4} />
      </div>
    );
  }

  const pending = affiliates.filter((a) => a.status === 'pending');
  const active = affiliates.filter((a) => a.status === 'active');

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Affiliate Program</h1>
          <p className="subtext">Manage partners earning commissions on referrals</p>
        </div>
      </div>

      {pending.length > 0 && (
        <section>
          <h2>Pending Approvals ({pending.length})</h2>
          <div className={s.affiliates}>
            {pending.map((aff) => (
              <div key={aff.id} className={s.card}>
                <div className={s.header}>
                  <div>
                    <div className={s.name}>{aff.name}</div>
                    <div className={s.email}>{aff.email}</div>
                  </div>
                  <span className="badge">Pending</span>
                </div>
                <div className={s.row}>
                  <span className={s.label}>Applied</span>
                  <span>{formatDate(aff.applied_at)}</span>
                </div>
                <div className={s.actions}>
                  <button
                    onClick={() => setApproveModal({ id: aff.id, name: aff.name })}
                    className="btn btn-primary"
                  >
                    <Icon name="check" /> Approve
                  </button>
                  <button
                    onClick={() => setRejectModal({ id: aff.id, name: aff.name })}
                    className="btn btn-outline"
                  >
                    <Icon name="x" /> Reject
                  </button>
                </div>
              </div>
            ))}
          </div>
        </section>
      )}

      {active.length > 0 && (
        <section>
          <h2>Active Affiliates ({active.length})</h2>
          <div className={s.table}>
            <div className={s.headerRow}>
              <div>Name</div>
              <div>Commission</div>
              <div>Earned</div>
              <div>Paid</div>
              <div>Links / Clicks</div>
              <div>Approved</div>
            </div>
            {active.map((aff) => (
              <div key={aff.id} className={s.row}>
                <div>
                  <div className={s.name}>{aff.name}</div>
                  <div className={s.email}>{aff.email}</div>
                </div>
                <div>{aff.commission_rate}%</div>
                <div>{money(aff.earned)}</div>
                <div>{money(aff.paid)}</div>
                <div>
                  {aff.num_links} / {aff.total_clicks}
                </div>
                <div>{aff.approved_at ? formatDate(aff.approved_at) : '—'}</div>
              </div>
            ))}
          </div>
        </section>
      )}

      {affiliates.length === 0 && <EmptyState title="No affiliates yet" message="Affiliates will show up here once they apply" />}

      {approveModal && (
        <div className="modal-overlay" onClick={() => setApproveModal(null)}>
          <div className="modal" onClick={(e) => e.stopPropagation()}>
            <div className="modal-head">
              <h2>Approve {approveModal.name}?</h2>
            </div>
            <div className="modal-body stack">
              <label>
                Commission Rate (%)
                <input
                  type="number"
                  value={commissionRate}
                  onChange={(e) => setCommissionRate(e.target.value)}
                  min="1"
                  max="50"
                  step="0.5"
                />
              </label>
            </div>
            <div className="modal-actions">
              <button onClick={() => setApproveModal(null)} className="btn btn-outline">
                Cancel
              </button>
              <button onClick={approve} disabled={busy} className="btn btn-primary">
                Approve
              </button>
            </div>
          </div>
        </div>
      )}

      {rejectModal && (
        <div className="modal-overlay" onClick={() => setRejectModal(null)}>
          <div className="modal" onClick={(e) => e.stopPropagation()}>
            <div className="modal-head">
              <h2>Reject {rejectModal.name}?</h2>
            </div>
            <div className="modal-body stack">
              <textarea
                placeholder="Reason (optional)"
                value={rejectReason}
                onChange={(e) => setRejectReason(e.target.value)}
                maxLength={500}
              />
            </div>
            <div className="modal-actions">
              <button onClick={() => setRejectModal(null)} className="btn btn-outline">
                Cancel
              </button>
              <button onClick={reject} disabled={busy} className="btn btn-primary btn-danger">
                Reject
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}
