import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { ReactNode, useCallback, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import PartnersNav from '@/components/PartnersNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import s from '@/styles/partners.module.css';

// Shared parts for the Partners product: partner programme, seller marketplace and app marketplace.

// Status word to [badge class, label]. Badge classes come from the shared pill styles.
const BADGES: Record<string, [string, string]> = {
  pending: ['pending', 'Pending'],
  approved: ['approved', 'Approved'],
  rejected: ['rejected', 'Rejected'],
  won: ['won', 'Won'],
  lost: ['lost', 'Lost'],
  open: ['open', 'Open'],
  billed: ['posted', 'Billed'],
  paid: ['paid', 'Paid'],
  void: ['void', 'Void'],
  draft: ['draft', 'Draft'],
  active: ['active', 'Active'],
  paused: ['waiting', 'Paused'],
  ended: ['inactive', 'Ended'],
  onboarding: ['waiting', 'Onboarding'],
  removed: ['inactive', 'Removed'],
  live: ['active', 'Live'],
  refunded: ['cancelled', 'Refunded'],
  installed: ['active', 'On'],
  requested: ['scheduled', 'Asked for']
};

export function Badge({ status, label }: { status: string; label?: string }) {
  const [tone, text] = BADGES[status] || ['', status];
  return <span className={`badge ${tone}`}>{label || text}</span>;
}

export const KIND_LABEL: Record<string, string> = { reseller: 'Reseller', referral: 'Referral partner', agency: 'Agency' };

export const pct = (value: number | string | null | undefined) =>
  `${Number(value || 0).toLocaleString(undefined, { maximumFractionDigits: 2 })}%`;

export const cash = (value: number | string | null | undefined, currency?: string) => money(value, currency || undefined);

export const portalUrl = (token: string) =>
  `${typeof window === 'undefined' ? 'https://api.get-ly.com' : window.location.origin}/partner/${token}`;

// One database read with a reload, the way every Partners page loads
export function useData<T>(schema: string, name: string, params?: Record<string, unknown>) {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState('');
  const key = JSON.stringify(params || {});
  const load = useCallback(async () => {
    try {
      setData(await rpc<T>(schema, name, params || {}));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [schema, name, key]);
  useEffect(() => { load(); }, [load]);
  return { data, error, load, setData };
}

export function PartnersPage({ title, line, actions, children }: { title: string; line?: ReactNode; actions?: ReactNode; children: ReactNode }) {
  return (
    <div className="stack">
      <PartnersNav />
      <div className="page-head">
        <div>
          <h1>{title}</h1>
          {line && <p className="muted">{line}</p>}
        </div>
        {actions && <div className={s.actions}>{actions}</div>}
      </div>
      {children}
    </div>
  );
}

// Loading and failure states, shaped like the page
export function Loading({ stats = 4, columns = 5 }: { stats?: number; columns?: number }) {
  return (
    <>
      {stats > 0 && <SkeletonStats count={stats} />}
      <SkeletonTable rows={5} columns={columns} />
    </>
  );
}

export function Failed({ what, error, retry }: { what: string; error: string; retry: () => void }) {
  return <ErrorNotice title={`${what} didn’t load`} message={error} onRetry={retry} />;
}

export function Stat({ label, value, note, href, tone }: { label: string; value: ReactNode; note?: ReactNode; href?: string; tone?: 'warn' | 'good' }) {
  const body = (
    <>
      <span className="stat-label">{label}</span>
      <span className={`stat-value ${tone === 'warn' ? s.warnValue : tone === 'good' ? s.goodValue : ''}`}>{value}</span>
      {note && <span className={s.statNote}>{note}</span>}
    </>
  );
  return href ? <Link href={href} className="card stat-link">{body}</Link> : <div className="card">{body}</div>;
}

// Shown wherever money moves in the seller marketplace
export function StripeNote() {
  return (
    <div className={s.callout}>
      <Icon name="info" size={16} />
      <span>
        <strong>Card payments and automatic payouts need Stripe Connect, which isn’t connected.</strong> Until it is, record orders here
        after the buyer pays you, and each payout run creates bills in Accounting that you pay the usual way. Fees and seller balances are kept for you either way.
      </span>
    </div>
  );
}
