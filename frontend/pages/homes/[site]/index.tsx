import type { GetServerSideProps } from 'next';
import { useMemo, useState } from 'react';
import { Enquire, Frame, Gone, HomeTile, Img, styles as h } from '@/components/property/PublicKit';
import { Shown, SiteCompany, TYPES } from '@/lib/property';
import { isGone, visit } from '@/lib/propertySite';

type Props = { site?: { company: SiteCompany; listings: Shown[] }; error?: string };

// Rendered on the server so search engines and link previews see the homes
export const getServerSideProps: GetServerSideProps<Props> = async ({ params, res }) => {
  try {
    return { props: { site: await visit('property_site_home', { p_slug: String(params?.site) }) } };
  } catch (err: any) {
    const gone = isGone(err.message);
    res.statusCode = gone ? 404 : 503;
    return { props: { error: gone ? err.message : 'This page didn’t load. Please try again in a minute.' } };
  }
};

export default function PropertySite({ site, error }: Props) {
  const [f, setF] = useState({ kind: '', type: '', place: '', beds: '' });
  const homes = site?.listings || [];
  const places = useMemo(
    () => [...new Set(homes.map((l) => l.area || l.city).filter(Boolean) as string[])].sort(),
    [homes],
  );
  const types = useMemo(() => [...new Set(homes.map((l) => l.property_type))].sort(), [homes]);
  if (!site) return <Gone message={error || 'This page isn’t available'} back={undefined} />;
  const { company } = site;
  const list = homes.filter(
    (l) =>
      (!f.kind || l.kind === f.kind) &&
      (!f.type || l.property_type === f.type) &&
      (!f.place || (l.area || l.city) === f.place) &&
      (!f.beds || Number(l.bedrooms || 0) >= Number(f.beds)),
  );
  const hero = company.hero_url || homes[0]?.photos[0];
  const both = new Set(homes.map((l) => l.kind)).size > 1;
  return (
    <Frame
      company={company}
      title={company.strapline ? `${company.name}: ${company.strapline}` : company.name}
      description={company.intro?.slice(0, 160)}
      image={hero}
    >
      {hero && (
        <div className={h.hero}>
          <Img src={hero} alt="" eager />
        </div>
      )}
      <section className={h.opening}>
        <h1>{company.strapline || company.name}</h1>
        {company.intro && <p>{company.intro}</p>}
      </section>
      <section className={h.section} aria-label="Homes">
        {homes.length > 3 && (
          <div className={h.filters}>
            {both && (
              <label>
                For
                <select value={f.kind} onChange={(e) => setF({ ...f, kind: e.target.value })}>
                  <option value="">Sale and rent</option>
                  <option value="sale">Sale</option>
                  <option value="rent">Rent</option>
                </select>
              </label>
            )}
            <label>
              Where
              <select value={f.place} onChange={(e) => setF({ ...f, place: e.target.value })}>
                <option value="">Anywhere</option>
                {places.map((p) => (
                  <option key={p}>{p}</option>
                ))}
              </select>
            </label>
            <label>
              Type
              <select value={f.type} onChange={(e) => setF({ ...f, type: e.target.value })}>
                <option value="">Any type</option>
                {types.map((t) => (
                  <option key={t} value={t}>
                    {TYPES[t] || t}
                  </option>
                ))}
              </select>
            </label>
            <label>
              Bedrooms
              <select value={f.beds} onChange={(e) => setF({ ...f, beds: e.target.value })}>
                <option value="">Any</option>
                {[1, 2, 3, 4, 5, 6].map((n) => (
                  <option key={n} value={n}>
                    {n} or more
                  </option>
                ))}
              </select>
            </label>
          </div>
        )}
        {list.length === 0 ? (
          <p className={h.none}>
            {homes.length
              ? 'No home matches. Try fewer filters, or tell us what you want below.'
              : 'Nothing is listed publicly at the moment. Tell us what you want below.'}
          </p>
        ) : (
          <div className={h.tiles}>
            {list.map((l) => (
              <HomeTile key={l.id} home={l} currency={company.currency} href={`/homes/${company.slug}/${l.number}`} />
            ))}
          </div>
        )}
      </section>
      <section className={`${h.section} ${h.narrow}`}>
        <Enquire company={company} />
      </section>
    </Frame>
  );
}
