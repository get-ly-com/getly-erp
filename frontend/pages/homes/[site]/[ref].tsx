import type { GetServerSideProps } from 'next';
import { Enquire, Frame, Gallery, Gone, HomeDetails, HomeTile, styles as h } from '@/components/property/PublicKit';
import { Shown, SiteCompany, placeText, priceText } from '@/lib/property';
import { isGone, visit } from '@/lib/propertySite';

type Props = { page?: { company: SiteCompany; listing: Shown; similar: Shown[] }; error?: string; back?: string };

export const getServerSideProps: GetServerSideProps<Props> = async ({ params, res }) => {
  const ref = String(params?.ref);
  const slug = String(params?.site);
  if (!/^\d{1,9}$/.test(ref)) return { notFound: true };
  try {
    return { props: { page: await visit('property_site_listing', { p_slug: slug, p_number: Number(ref) }) } };
  } catch (err: any) {
    const gone = isGone(err.message);
    res.statusCode = gone ? 404 : 503;
    return {
      props: {
        error: gone ? err.message : 'This page didn’t load. Please try again in a minute.',
        ...(/market/.test(err.message) ? { back: `/homes/${encodeURIComponent(slug)}` } : {}),
      },
    };
  }
};

export default function PropertyPage({ page, error, back }: Props) {
  if (!page) return <Gone message={error || 'This page isn’t available'} back={back} />;
  const { company, listing: l, similar } = page;
  return (
    <Frame
      company={company}
      title={`${l.title} | ${company.name}`}
      description={l.headline || l.description?.slice(0, 160)}
      image={l.photos[0]}
    >
      <div className={h.section}>
        <Gallery photos={l.photos} title={l.title} />
      </div>
      <div className={`${h.section} ${h.split}`}>
        <article>
          <p className={h.quiet}>{placeText(l)}</p>
          <h1>{l.title}</h1>
          <p className={h.price}>
            {priceText(l, company.currency)}
            {l.status === 'under_offer' && ', under offer'}
          </p>
          <HomeDetails home={l} currency={company.currency} />
        </article>
        <aside>
          <Enquire company={company} home={l} />
        </aside>
      </div>
      {similar.length > 0 && (
        <section className={h.section}>
          <h2>Other homes</h2>
          <div className={h.tiles}>
            {similar.map((x) => (
              <HomeTile key={x.id} home={x} currency={company.currency} href={`/homes/${company.slug}/${x.number}`} />
            ))}
          </div>
        </section>
      )}
    </Frame>
  );
}
