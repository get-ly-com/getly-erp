import Link from 'next/link';
import { useRouter } from 'next/router';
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

export function Stat({ label, value, note, href, tone }: { label: string; value: ReactNode; note?: ReactNode; href?: string; tone?: 'warn' | 'good' | 'bad' }) {
  const body = (
    <>
      <span className="stat-label">{label}</span>
      <span className={`stat-value ${tone === 'warn' ? s.warnValue : tone === 'good' ? s.goodValue : tone === 'bad' ? s.badValue : ''}`}>{value}</span>
      {note && <span className={s.statNote}>{note}</span>}
    </>
  );
  return href ? <Link href={href} className="card stat-link">{body}</Link> : <div className="card">{body}</div>;
}

// What needs a person next, at the top of a page. Each item names the problem in words (never colour alone)
// and offers the one action that fixes it. With nothing to do, a short all-clear line instead.
export type AttentionItem = { key: string; badge: string; tone: string; text: ReactNode; href?: string; onClick?: () => void; action?: string };
export function Attention({ items, clear }: { items: AttentionItem[]; clear: string }) {
  if (!items.length) return <p className={s.allClear}><Icon name="check" size={16} /> {clear}</p>;
  return (
    <section className={s.attention} aria-label="Needs attention">
      <h2>Needs attention</h2>
      <ul>
        {items.map((item) => (
          <li key={item.key}>
            <span className={`badge ${item.tone}`}>{item.badge}</span>
            <span className={s.attentionText}>{item.text}</span>
            {item.action && (item.href
              ? <Link className="button small always" href={item.href}>{item.action}</Link>
              : item.onClick && <button type="button" className="small always" onClick={item.onClick}>{item.action}</button>)}
          </li>
        ))}
      </ul>
    </section>
  );
}

// Search plus the one or two filters people use, a live count and a way back to everything
export function FilterBar({ search, onSearch, placeholder, children, active, onClear, shown, noun }: {
  search?: string; onSearch?: (value: string) => void; placeholder?: string; children?: ReactNode;
  active: boolean; onClear: () => void; shown: number; noun: [string, string];
}) {
  return (
    <div className={s.filterBar}>
      {onSearch && (
        <label className={s.search}>Search
          <input type="search" value={search || ''} onChange={(e) => onSearch(e.target.value)} placeholder={placeholder} />
        </label>
      )}
      {children}
      {active && <button type="button" className="small ghost" onClick={onClear}>Clear filters</button>}
      <p className="sr-only" role="status" aria-live="polite">{shown} {shown === 1 ? noun[0] : noun[1]} shown</p>
    </div>
  );
}

// A filter kept in the address bar, so a filtered view can be shared or bookmarked
export function useQueryFilter<T extends string>(name: string, allowed: readonly T[], fallback: T): [T, (value: T) => void] {
  const router = useRouter();
  const [value, setValue] = useState<T>(fallback);
  useEffect(() => {
    if (!router.isReady) return;
    const raw = router.query[name];
    if (typeof raw === 'string' && (allowed as readonly string[]).includes(raw)) setValue(raw as T);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [router.isReady]);
  const set = (next: T) => {
    setValue(next);
    const query = { ...router.query };
    if (next === fallback) delete query[name]; else query[name] = next;
    router.replace({ pathname: router.pathname, query }, undefined, { shallow: true });
  };
  return [value, set];
}

export const matches = (needle: string, ...fields: unknown[]) =>
  !needle.trim() || fields.some((field) => String(field ?? '').toLowerCase().includes(needle.trim().toLowerCase()));

export const daysSince = (value: string | null | undefined) =>
  value ? Math.floor((Date.now() - new Date(value).getTime()) / 86400000) : 0;

// Shown wherever money moves in the seller marketplace
export function StripeNote({ ready }: { ready?: boolean }) {
  return (
    <div className={s.callout}>
      <Icon name="info" size={16} />
      {ready ? (
        <span>
          <strong>Stripe Connect payouts are available.</strong> Set up each seller’s Stripe payouts from their page in Sellers; once Stripe has
          checked them, payout runs send their money straight to them by Stripe transfer and mark the payout bill paid.
        </span>
      ) : (
        <span>
          <strong>Automatic payouts use Stripe Connect on your own Stripe account.</strong> Connect Stripe as your card provider in Shop settings
          to switch it on. Until then, record orders here after the buyer pays you, and each payout run creates bills in Accounting that you pay
          the usual way. Fees and seller balances are kept for you either way.
        </span>
      )}
    </div>
  );
}
