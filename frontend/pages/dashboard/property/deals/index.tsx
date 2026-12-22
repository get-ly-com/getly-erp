import Link from 'next/link';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import OfferRow, { Offer } from '@/components/property/OfferRow';
import PropertyNav, { Photo, styles as s } from '@/components/property/kit';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate } from '@/lib/api';
import { wholeMoney } from '@/lib/property';

export default function DealsPage() {
  return (
    <AppShell>
      <Deals />
    </AppShell>
  );
}

function Deals() {
  const { data, error, reload } = useRpc<any>('crm', 'property_deals_overview');
  if (!data)
    return (
      <div className="stack">
        <PropertyNav />
        {error ? (
          <ErrorNotice title="Deals didn’t load" message={error} onRetry={reload} />
        ) : (
          <SkeletonTable rows={5} columns={4} />
        )}
      </div>
    );
  const open = data.deals.filter((d: any) => d.status === 'open');
  const past = data.deals.filter((d: any) => d.status !== 'open');
  const row = (d: any) => (
    <li key={d.id}>
      <span className={s.thumb}>
        <Photo src={d.photo} />
      </span>
      <div className={s.grow}>
        <strong>
          <Link href={`/dashboard/property/deals/${d.id}`}>{d.title}</Link>
        </strong>
        <span className="small">
          {d.buyer}, {wholeMoney(d.price, data.currency)}
        </span>
        <span className="muted small">
          {[
            d.status === 'open'
              ? d.next
                ? `Next: ${d.next}`
                : 'Ready to complete'
              : d.status === 'completed'
                ? `Completed ${formatDate(d.completed_on)}`
                : 'Cancelled',
            d.agent,
            d.status === 'open' && d.target_date ? `due ${formatDate(d.target_date)}` : '',
          ]
            .filter(Boolean)
            .join(' · ')}
        </span>
      </div>
      <div className={s.grow} style={{ maxWidth: 200 }}>
        <span className="small">
          {d.done} of {d.steps} steps
        </span>
        <span className={s.bar}>
          <span style={{ width: `${d.steps ? (d.done / d.steps) * 100 : 0}%` }} />
        </span>
      </div>
      <div style={{ textAlign: 'right' }}>
        <strong>{wholeMoney(d.commission, data.currency)}</strong>
        <div className="muted small">commission</div>
      </div>
    </li>
  );
  return (
    <div className="stack">
      <PageHead title="Offers and deals" line="From the first figure to completion and commission." />
      <PropertyNav />
      {error && <ErrorNotice message={error} onRetry={reload} />}
      {data.offers.length === 0 && data.deals.length === 0 ? (
        <EmptyState
          icon="money"
          title="No offers yet"
          line="Open a listing and add an offer when one comes in."
          action={{ label: 'See listings', href: '/dashboard/property/listings' }}
        />
      ) : (
        <>
          <section className="card">
            <h2>Offers to answer</h2>
            {data.offers.length === 0 ? (
              <p className="muted">Every offer has an answer.</p>
            ) : (
              <ul className={s.list}>
                {data.offers.map((o: Offer) => (
                  <OfferRow key={o.id} offer={o} currency={data.currency} onChanged={reload} />
                ))}
              </ul>
            )}
          </section>
          <section className="card">
            <h2>Deals in progress</h2>
            {open.length === 0 ? (
              <p className="muted">No open deals. Accepting an offer starts one.</p>
            ) : (
              <ul className={s.list}>{open.map(row)}</ul>
            )}
          </section>
          {past.length > 0 && (
            <section className="card">
              <h2>Finished</h2>
              <ul className={s.list}>{past.map(row)}</ul>
            </section>
          )}
        </>
      )}
    </div>
  );
}
