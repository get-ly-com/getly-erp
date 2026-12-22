import Link from 'next/link';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import PropertyNav, { Attention, Photo, crm, styles as s, when } from '@/components/property/kit';
import HomeCard from '@/components/property/HomeCard';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { wholeMoney } from '@/lib/property';
import useSubmit from '@/lib/useSubmit';

export default function PropertyHome() {
  return (
    <AppShell>
      <Overview />
    </AppShell>
  );
}

const many = (n: number, one: string, more = `${one}s`) => `${n} ${n === 1 ? one : more}`;

function Overview() {
  const account = useAccount();
  const { data, error, reload } = useRpc<any>('crm', 'property_overview');
  const { busy, run } = useSubmit();
  const handled = (id: string) =>
    run(async () => {
      try {
        await crm('set_property_enquiry_handled', { p_id: id });
        toast.success('Marked as answered');
        await reload();
      } catch (err: any) {
        toast.error('Could not update it', { detail: err.message });
      }
    });
  if (!data)
    return (
      <div className="stack">
        <PropertyNav />
        {error ? (
          <ErrorNotice title="Property didn’t load" message={error} onRetry={reload} />
        ) : (
          <SkeletonTable rows={4} columns={4} />
        )}
      </div>
    );
  const a = data.attention;
  const l = data.listings;
  return (
    <div className="stack">
      <PageHead title="Property" line="Your homes on the market, the people looking, and the deals in progress.">
        {account?.canEdit && (
          <Link className="button primary" href="/dashboard/property/listings/new">
            New listing
          </Link>
        )}
      </PageHead>
      <PropertyNav />
      {error && <ErrorNotice message={error} onRetry={reload} />}
      <div className="stats">
        <Link className="card" href="/dashboard/property/listings">
          <span className="muted small">On the market</span>
          <strong>{l.available}</strong>
          <span className="muted small">
            {l.private} off-market, {l.under_offer} under offer
          </span>
        </Link>
        <div className="card">
          <span className="muted small">Value for sale</span>
          <strong>{wholeMoney(l.sale_value, data.currency)}</strong>
          <span className="muted small">On the market and under offer</span>
        </div>
        <Link className="card" href="/dashboard/property/deals">
          <span className="muted small">Commission in progress</span>
          <strong>{wholeMoney(data.commission.in_progress, data.currency)}</strong>
          <span className="muted small">{many(data.commission.open, 'open deal')}</span>
        </Link>
        <div className="card">
          <span className="muted small">Commission this year</span>
          <strong>{wholeMoney(data.commission.this_year, data.currency)}</strong>
          <span className="muted small">Completed deals</span>
        </div>
      </div>
      <Attention
        items={[
          {
            show: a.offers_ending > 0,
            text: `${many(a.offers_ending, 'offer runs', 'offers run')} out within 2 days`,
            href: '/dashboard/property/deals',
            action: 'Answer offers',
          },
          {
            show: a.offers > 0 && a.offers_ending === 0,
            text: `${many(a.offers, 'offer needs', 'offers need')} an answer`,
            href: '/dashboard/property/deals',
            action: 'See offers',
          },
          {
            show: a.steps > 0,
            text: `${many(a.steps, 'deal step is', 'deal steps are')} overdue`,
            href: '/dashboard/property/deals',
            action: 'Open deals',
          },
          {
            show: a.feedback > 0,
            text: `${many(a.feedback, 'viewing has', 'viewings have')} no feedback yet`,
            href: '/dashboard/property/viewings',
            action: 'Add feedback',
          },
          {
            show: a.permits > 0,
            text: `${many(a.permits, 'advertising permit runs', 'advertising permits run')} out within 30 days`,
            href: '/dashboard/property/listings',
            action: 'See listings',
          },
          {
            show: a.mandates > 0,
            text: `${many(a.mandates, 'owner agreement runs', 'owner agreements run')} out within 30 days`,
            href: '/dashboard/property/listings',
            action: 'See listings',
          },
        ]}
      />
      <div className={s.columns}>
        <section className="card">
          <h2>New enquiries</h2>
          {data.enquiries.length === 0 ? (
            <p className="muted">No one is waiting for a reply.</p>
          ) : (
            <ul className={s.list}>
              {data.enquiries.map((e: any) => (
                <li key={e.id}>
                  <div className={s.grow}>
                    <strong>
                      <Link href={`/dashboard/crm/contact/${e.contact_id}`}>{e.name}</Link>
                    </strong>
                    <span className="small">
                      {e.wants_viewing ? 'Wants a viewing' : 'Question'}
                      {e.title ? (
                        <>
                          {' '}
                          about <Link href={`/dashboard/property/listings/${e.listing_id}`}>{e.title}</Link>
                        </>
                      ) : (
                        ''
                      )}
                    </span>
                    {e.message && <span className="muted small">{e.message}</span>}
                    <span className="muted small">
                      {[e.phone, e.email, when(e.created_at)].filter(Boolean).join(' · ')}
                    </span>
                  </div>
                  {account?.canEdit && (
                    <div className={s.row}>
                      {e.listing_id && (
                        <Link
                          className="button small"
                          href={`/dashboard/property/viewings?listing=${e.listing_id}&contact=${e.contact_id}`}
                        >
                          Book viewing
                        </Link>
                      )}
                      <button className="small" disabled={busy} onClick={() => handled(e.id)}>
                        Answered
                      </button>
                    </div>
                  )}
                </li>
              ))}
            </ul>
          )}
        </section>
        <section className="card">
          <h2>Next viewings</h2>
          {data.viewings.length === 0 ? (
            <p className="muted">
              Nothing booked.
              {account?.canEdit && (
                <>
                  {' '}
                  <Link href="/dashboard/property/viewings">Book a viewing</Link>
                </>
              )}
            </p>
          ) : (
            <ul className={s.list}>
              {data.viewings.map((v: any) => (
                <li key={v.id}>
                  <span className={s.thumb}>
                    <Photo src={v.photo} />
                  </span>
                  <div className={s.grow}>
                    <strong>{when(v.starts_at)}</strong>
                    <span className="small">{v.title}</span>
                    <span className="muted small">
                      {v.name}
                      {v.agent ? `, with ${v.agent}` : ''}
                    </span>
                  </div>
                </li>
              ))}
            </ul>
          )}
        </section>
      </div>
      {data.featured.length > 0 ? (
        <section className="card">
          <h2>Highest value on the market</h2>
          <div className={s.grid}>
            {data.featured.map((c: any) => (
              <HomeCard key={c.id} home={c} currency={data.currency} />
            ))}
          </div>
        </section>
      ) : (
        <EmptyState
          icon="company"
          title={l.draft ? 'Nothing on the market yet' : 'Add your first property'}
          line="Add the photos, price and description, then put it on the market."
          action={
            account?.canEdit
              ? {
                  label: l.draft ? 'Finish your drafts' : 'New listing',
                  href: l.draft ? '/dashboard/property/listings' : '/dashboard/property/listings/new',
                }
              : undefined
          }
        />
      )}
    </div>
  );
}
