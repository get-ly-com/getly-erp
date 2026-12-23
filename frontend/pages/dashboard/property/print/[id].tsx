import { useRouter } from 'next/router';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import displayFont from '@/components/property/displayFont';
import { Facts, Photo, styles as s } from '@/components/property/kit';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money, queryId } from '@/lib/api';
import { FURNISHING, areaText, placeText, priceText, statusName, wholeMoney } from '@/lib/property';

// Three printed pages: a brochure for buyers, a progress report for the owner, and an owner's rent statement.
export default function PrintPage() {
  const { query, isReady } = useRouter();
  const id = queryId(query.id);
  if (!isReady || !id)
    return (
      <AppShell>
        <SkeletonTable rows={6} columns={2} />
      </AppShell>
    );
  return (
    <AppShell>
      {query.as === 'statement' ? (
        <Statement id={id} from={String(query.from || '')} to={String(query.to || '')} />
      ) : (
        <Listing id={id} report={query.as === 'report'} />
      )}
    </AppShell>
  );
}

const Head = ({ title }: { title: string }) => {
  const router = useRouter();
  return (
    <div className="no-print">
      <PageHead title={title}>
        <button onClick={() => router.back()}>Back</button>
        <button className="primary" onClick={() => window.print()}>
          Print or save as PDF
        </button>
      </PageHead>
    </div>
  );
};

function Listing({ id, report }: { id: string; report: boolean }) {
  const { data: l, error, reload } = useRpc<any>('crm', 'get_property_listing', { p_id: id });
  const { data: site } = useRpc<any>('crm', 'get_property_site');
  if (!l) return error ? <ErrorNotice message={error} onRetry={reload} /> : <SkeletonTable rows={6} columns={2} />;
  const firm = site?.name || l.company;
  const foot = (
    <footer className={s.sheetFoot}>
      <strong>{firm}</strong>
      <span>{[l.agent, site?.phone, site?.email].filter(Boolean).join(' · ')}</span>
    </footer>
  );
  const done = l.viewings.filter((v: any) => v.status === 'done');
  const said = done.filter((v: any) => v.feedback);
  const openOffers = l.offers.filter((o: any) => ['open', 'countered', 'accepted'].includes(o.status));
  return (
    <div className="stack">
      <Head title={report ? 'Owner’s report' : 'Brochure'} />
      {report ? (
        <article className={`${s.sheet} ${displayFont.variable}`}>
          <p className="muted">
            Report for {l.owner || 'the owner'}, {formatDate(new Date().toISOString().slice(0, 10))}
          </p>
          <h1>{l.title}</h1>
          <p>
            {[
              placeText(l),
              statusName(l.status, l.kind),
              l.price ? priceText({ ...l, price_on_request: false }, l.currency) : '',
            ]
              .filter(Boolean)
              .join(' · ')}
          </p>
          <h2>Interest so far</h2>
          <Facts
            items={[
              ['On the market since', l.listed_on && formatDate(l.listed_on)],
              ['Website views', l.views.total],
              ['Views in 30 days', l.views.last_30],
              ['Enquiries', l.enquiries.length],
              ['Viewings done', done.length],
              ['Viewings booked', l.viewings.filter((v: any) => v.status === 'booked').length],
              ['Offers', l.offers.length],
            ]}
          />
          <h2>What visitors said</h2>
          {said.length === 0 ? (
            <p>No feedback yet.</p>
          ) : (
            <ul>
              {said.map((v: any) => (
                <li key={v.id}>
                  {formatDate(v.starts_at.slice(0, 10))}: “{v.feedback}”
                </li>
              ))}
            </ul>
          )}
          <h2>Offers on the table</h2>
          {openOffers.length === 0 ? (
            <p>None at the moment.</p>
          ) : (
            <ul>
              {openOffers.map((o: any) => (
                <li key={o.id}>
                  {wholeMoney(o.amount, l.currency)}, {formatDate(o.at.slice(0, 10))}
                  {o.conditions ? `. ${o.conditions}` : ''}
                </li>
              ))}
            </ul>
          )}
          {l.prices.length > 0 && (
            <>
              <h2>Price changes</h2>
              <ul>
                {l.prices.map((p: any) => (
                  <li key={p.at}>
                    {formatDate(p.at.slice(0, 10))}: {p.old ? wholeMoney(p.old, l.currency) : 'no price'} to{' '}
                    {p.new ? wholeMoney(p.new, l.currency) : 'no price'}
                  </li>
                ))}
              </ul>
            </>
          )}
          {foot}
        </article>
      ) : (
        <article className={`${s.sheet} ${displayFont.variable}`}>
          <div className={s.sheetCover}>
            <Photo src={l.photos[0]} alt={l.title} />
          </div>
          <h1>{l.title}</h1>
          <p>{[placeText(l), priceText(l, l.currency)].filter(Boolean).join(' · ')}</p>
          {l.headline && <h2>{l.headline}</h2>}
          {l.description && <p className={s.text}>{l.description}</p>}
          <h2>Details</h2>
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
              ['Reference', l.number],
              ['Permit', l.permit_number],
            ]}
          />
          {l.features.length > 0 && (
            <>
              <h2>Features</h2>
              <p>{l.features.join(', ')}</p>
            </>
          )}
          {l.photos.length > 1 && (
            <div className={s.sheetPhotos}>
              {l.photos.slice(1, 9).map((p: string, i: number) => (
                <div key={p}>
                  <Photo src={p} alt={`Photo ${i + 2}`} />
                </div>
              ))}
            </div>
          )}
          {l.floor_plans.length > 0 && (
            <>
              <h2>Floor plans</h2>
              {l.floor_plans.map((p: string, i: number) => (
                <img
                  key={p}
                  src={p}
                  alt={`Floor plan ${i + 1}`}
                  style={{ maxWidth: '100%' }}
                  referrerPolicy="no-referrer"
                />
              ))}
            </>
          )}
          {foot}
        </article>
      )}
    </div>
  );
}

function Statement({ id, from, to }: { id: string; from: string; to: string }) {
  const {
    data: x,
    error,
    reload,
  } = useRpc<any>('accounting', 'get_property_owner_statement', {
    p_property: id,
    p_from: from || null,
    p_to: to || null,
  });
  if (!x) return error ? <ErrorNotice message={error} onRetry={reload} /> : <SkeletonTable rows={6} columns={2} />;
  const m = (n: number) => money(n, x.currency);
  return (
    <div className="stack">
      <Head title="Owner’s statement" />
      <article className={`${s.sheet} ${displayFont.variable}`}>
        <p className="muted">{x.company}</p>
        <h1>{x.property}</h1>
        <p>
          Statement for {x.owner}, {formatDate(x.from)} to {formatDate(x.to)}
        </p>
        <table style={{ width: '100%' }}>
          <thead>
            <tr>
              <th>Date</th>
              <th>Detail</th>
              <th className="num">Amount</th>
            </tr>
          </thead>
          <tbody>
            <tr>
              <td>{formatDate(x.from)}</td>
              <td>Balance brought forward</td>
              <td className="num">{m(x.opening)}</td>
            </tr>
            {x.lines.map((l: any, i: number) => (
              <tr key={i}>
                <td>{formatDate(l.date)}</td>
                <td>{l.detail}</td>
                <td className="num">{m(l.amount)}</td>
              </tr>
            ))}
            <tr>
              <td />
              <td>
                <strong>Balance held for you</strong>
              </td>
              <td className="num">
                <strong>{m(x.totals.closing)}</strong>
              </td>
            </tr>
          </tbody>
        </table>
        <h2>Summary</h2>
        <Facts
          items={[
            ['Rent received', m(x.totals.rent)],
            ['Management fee', m(x.totals.fee)],
            ['Costs', m(x.totals.cost)],
            ['Paid to you', m(x.totals.payout)],
            ['Kept back for repairs', Number(x.keep_back) ? m(x.keep_back) : null],
          ]}
        />
      </article>
    </div>
  );
}
