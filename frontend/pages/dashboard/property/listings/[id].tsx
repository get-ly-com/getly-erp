import Link from 'next/link';
import { useRouter } from 'next/router';
import { useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import ErrorNotice from '@/components/ErrorNotice';
import ListingForm from '@/components/property/ListingForm';
import OfferForm from '@/components/property/OfferForm';
import OfferRow from '@/components/property/OfferRow';
import PropertyNav, { Facts, Photo, StatusBadge, crm, styles as s, when } from '@/components/property/kit';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, queryId } from '@/lib/api';
import { FINANCE, FURNISHING, TYPES, areaText, placeText, priceText, wholeMoney } from '@/lib/property';
import useSubmit from '@/lib/useSubmit';

export default function ListingPage() {
  const id = queryId(useRouter().query.id);
  return <AppShell>{id ? <Listing key={id} id={id} /> : <SkeletonTable rows={6} columns={3} />}</AppShell>;
}

const SEEN: Record<string, string> = {
  booked: 'Booked',
  done: 'Done',
  cancelled: 'Cancelled',
  no_show: 'Did not come',
};

function Listing({ id }: { id: string }) {
  const router = useRouter();
  const account = useAccount();
  const { data: l, error, reload } = useRpc<any>('crm', 'get_property_listing', { p_id: id });
  const [editing, setEditing] = useState(false);
  const [offering, setOffering] = useState(false);
  const { data: options } = useRpc<any>('crm', 'property_listings_overview', {}, !editing);
  const { busy, run } = useSubmit();
  if (!l)
    return (
      <div className="stack">
        <PropertyNav />
        {error ? (
          <ErrorNotice title="This listing didn’t load" message={error} onRetry={reload} />
        ) : (
          <SkeletonTable rows={6} columns={3} />
        )}
      </div>
    );

  const act = (what: string, task: () => Promise<unknown>, after?: () => void) =>
    run(async () => {
      try {
        await task();
        toast.success(what);
        if (after) after();
        else await reload();
      } catch (err: any) {
        toast.error('That didn’t work', { detail: err.message });
      }
    });
  const status = (to: string, said: string) =>
    act(said, () => crm('set_property_listing_status', { p_id: id, p_status: to }));
  const remove = async () => {
    if (
      await confirmDialog(`Delete ${l.title}? This draft is deleted for good.`, {
        confirmLabel: 'Delete draft',
        danger: true,
      })
    )
      act(
        'Draft deleted',
        () => crm('delete_property_listing', { p_id: id }),
        () => router.push('/dashboard/property/listings'),
      );
  };
  const market = l.status === 'available' || l.status === 'under_offer';
  const live = l.site?.enabled && market && !l.is_private && l.missing.length === 0;

  if (editing)
    return (
      <div className="stack">
        <PageHead title={`Edit ${l.title}`} />
        <PropertyNav />
        {options ? (
          <ListingForm
            listing={l}
            options={options}
            onCancel={() => setEditing(false)}
            onSaved={async () => {
              toast.success('Saved');
              await reload();
              setEditing(false);
            }}
          />
        ) : (
          <SkeletonTable rows={6} columns={3} />
        )}
      </div>
    );

  return (
    <div className="stack">
      <PageHead
        title={l.title}
        line={[`Ref ${l.number}`, TYPES[l.property_type], placeText(l)].filter(Boolean).join(' · ')}
      >
        {account?.canEdit && l.status === 'available' && (
          <button disabled={busy} onClick={() => status('withdrawn', 'Taken off the market')}>
            Take off the market
          </button>
        )}
        {account?.canEdit && (l.status === 'draft' || l.status === 'withdrawn' || l.status === 'closed') && (
          <button
            className="primary"
            disabled={busy || l.missing.length > 0}
            onClick={() => status('available', 'On the market')}
          >
            Put on the market
          </button>
        )}
        {account?.canEdit && <button onClick={() => setEditing(true)}>Edit</button>}
      </PageHead>
      <PropertyNav />
      {error && <ErrorNotice message={error} onRetry={reload} />}
      {l.photos.length > 0 && (
        <div className={`${s.hero} ${l.photos.length < 3 ? s.single : ''}`}>
          {l.photos.slice(0, l.photos.length < 3 ? 1 : 3).map((p: string, i: number) => (
            <div key={p}>
              <Photo src={p} alt={`${l.title}, photo ${i + 1}`} />
            </div>
          ))}
        </div>
      )}
      <div className={s.row}>
        <StatusBadge status={l.status} kind={l.kind} />
        {l.is_private && <span className="badge inactive">Off-market</span>}
        <Link href={`/dashboard/property/print/${id}?as=brochure`}>Brochure</Link>
        <Link href={`/dashboard/property/print/${id}?as=report`}>Owner’s report</Link>
        {live && (
          <a href={`/homes/${l.site.slug}/${l.number}`} target="_blank" rel="noreferrer">
            See it on the website
          </a>
        )}
        {l.deal_id && <Link href={`/dashboard/property/deals/${l.deal_id}`}>Open the deal</Link>}
      </div>
      {l.missing.length > 0 && l.status !== 'closed' && (
        <section className={`card ${s.attention}`}>
          <h2>{market ? 'Fix this to keep it on the website' : 'Before it goes on the market'}</h2>
          <ul>
            {l.missing.map((m: string) => (
              <li key={m}>{m}</li>
            ))}
          </ul>
        </section>
      )}
      <div className={s.columns}>
        <div className="stack">
          <section className="card">
            <h2>
              {l.price && l.price_on_request
                ? `${priceText({ ...l, price_on_request: false }, l.currency)} (the public sees “Price on request”)`
                : priceText(l, l.currency)}
            </h2>
            {l.headline && (
              <p>
                <strong>{l.headline}</strong>
              </p>
            )}
            <Facts
              items={[
                ['Bedrooms', l.bedrooms === 0 ? 'Studio' : l.bedrooms],
                ['Bathrooms', l.bathrooms && Number(l.bathrooms)],
                ['Parking', l.parking],
                ['Inside', areaText(l.area_sqm)],
                ['Plot', areaText(l.plot_sqm)],
                ['Floor', l.floor],
                ['Built', l.year_built],
                ['Furnishing', l.furnishing && FURNISHING[l.furnishing]],
                ['Tenure', l.tenure],
                ['Service charge a year', l.service_charge && wholeMoney(l.service_charge, l.currency)],
                ['Ready from', l.ready_on && formatDate(l.ready_on)],
              ]}
            />
            {l.description && <p className={s.text}>{l.description}</p>}
            {l.features.length > 0 && (
              <p>
                <strong>Features:</strong> {l.features.join(', ')}
              </p>
            )}
          </section>
          <section className="card">
            <div className={s.between}>
              <h2>Offers</h2>
              {market && account?.canEdit && !offering && (
                <button className="small" onClick={() => setOffering(true)}>
                  Add an offer
                </button>
              )}
            </div>
            {offering && (
              <OfferForm
                listingId={id}
                currency={l.currency}
                onCancel={() => setOffering(false)}
                onSaved={async () => {
                  setOffering(false);
                  await reload();
                }}
              />
            )}
            {l.offers.length === 0 ? (
              !offering && <p className="muted">No offers yet.</p>
            ) : (
              <ul className={s.list}>
                {l.offers.map((o: any) => (
                  <OfferRow key={o.id} offer={{ ...o, asking: l.price }} currency={l.currency} onChanged={reload} />
                ))}
              </ul>
            )}
          </section>
          <section className="card">
            <div className={s.between}>
              <h2>Viewings</h2>
              {market && account?.canEdit && (
                <Link className="button small" href={`/dashboard/property/viewings?listing=${id}`}>
                  Book a viewing
                </Link>
              )}
            </div>
            {l.viewings.length === 0 ? (
              <p className="muted">No viewings yet.</p>
            ) : (
              <ul className={s.list}>
                {l.viewings.map((v: any) => (
                  <li key={v.id}>
                    <div className={s.grow}>
                      <strong>{v.name}</strong>
                      <span className="muted small">
                        {when(v.starts_at)}
                        {v.agent ? `, with ${v.agent}` : ''}
                      </span>
                      {v.feedback && <span className="small">“{v.feedback}”</span>}
                    </div>
                    <span className="small">
                      {SEEN[v.status]}
                      {v.interest ? `, interest ${v.interest} of 5` : ''}
                    </span>
                  </li>
                ))}
              </ul>
            )}
          </section>
        </div>
        <div className="stack">
          <section className="card">
            <h2>People who may want it</h2>
            {l.matches.length === 0 ? (
              <p className="muted">
                No buyer on your list fits yet.
                {account?.canEdit && (
                  <>
                    {' '}
                    <Link href="/dashboard/property/buyers">Add buyers</Link>
                  </>
                )}
              </p>
            ) : (
              <ul className={s.list}>
                {l.matches.map((m: any) => (
                  <li key={m.requirement_id}>
                    <div className={s.grow}>
                      <strong>
                        <Link href={`/dashboard/crm/contact/${m.contact_id}`}>{m.name}</Link>
                      </strong>
                      <span className="small">{m.yes.join(', ')}</span>
                      {m.no.length > 0 && <span className="muted small">{m.no.join(', ')}</span>}
                      {m.finance === 'cash' && <span className="muted small">{FINANCE.cash} buyer</span>}
                    </div>
                    <strong>{m.score}%</strong>
                  </li>
                ))}
              </ul>
            )}
          </section>
          <section className="card">
            <h2>Interest so far</h2>
            <Facts
              items={[
                ['Website views', l.views.total],
                ['Views in 30 days', l.views.last_30],
                ['Enquiries', l.enquiries.length],
                ['Viewings done', l.viewings.filter((v: any) => v.status === 'done').length],
              ]}
            />
          </section>
          <section className="card">
            <h2>Only your team sees this</h2>
            <Facts
              items={[
                ['Owner', l.owner && <Link href={`/dashboard/crm/contact/${l.owner_contact_id}`}>{l.owner}</Link>],
                ['Agent', l.agent],
                ['Address', l.address],
                ['Agreement', l.mandate === 'exclusive' ? 'Exclusive to us' : 'Open'],
                ['Agreement ends', l.mandate_ends && formatDate(l.mandate_ends)],
                ['Commission', l.commission_percent !== null && `${Number(l.commission_percent)}%`],
                ['Permit', l.permit_number],
                ['Permit ends', l.permit_ends && formatDate(l.permit_ends)],
                ['Unit in Accounting', l.unit],
              ]}
            />
            {l.private_note && <p className={s.text}>{l.private_note}</p>}
          </section>
          {l.prices.length > 0 && (
            <section className="card">
              <h2>Price changes</h2>
              <ul className={s.list}>
                {l.prices.map((p: any) => (
                  <li key={p.at}>
                    <span>
                      {p.old ? wholeMoney(p.old, l.currency) : 'No price'} to{' '}
                      {p.new ? wholeMoney(p.new, l.currency) : 'no price'}
                    </span>
                    <span className="muted small">{formatDate(p.at.slice(0, 10))}</span>
                  </li>
                ))}
              </ul>
            </section>
          )}
          {l.status === 'draft' && account?.isManager && (
            <div>
              <button className="danger" disabled={busy} onClick={remove}>
                Delete draft
              </button>
            </div>
          )}
        </div>
      </div>
    </div>
  );
}
