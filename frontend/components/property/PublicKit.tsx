import Head from 'next/head';
import Link from 'next/link';
import { FormEvent, ReactNode, useCallback, useEffect, useRef, useState } from 'react';
import displayFont from '@/components/property/displayFont';
import {
  FURNISHING,
  Shown,
  SiteCompany,
  areaText,
  factsLine,
  placeText,
  playerUrl,
  priceText,
  whatsappLink,
  wholeMoney,
} from '@/lib/property';
import { visit } from '@/lib/propertySite';
import useSubmit from '@/lib/useSubmit';
import h from '@/styles/homes.module.css';

export { h as styles };

export function Frame({
  company,
  title,
  description,
  image,
  secret,
  children,
}: {
  company?: SiteCompany | null;
  title: string;
  description?: string | null;
  image?: string | null;
  secret?: boolean;
  children: ReactNode;
}) {
  const home = company?.slug && !secret ? `/homes/${company.slug}` : null;
  return (
    <div className={`${h.site} ${displayFont.variable}`}>
      <Head>
        <title>{title}</title>
        {secret ? (
          <>
            <meta name="robots" content="noindex, nofollow" />
            <meta name="referrer" content="no-referrer" />
          </>
        ) : (
          <>
            {description && <meta name="description" content={description} />}
            <meta property="og:title" content={title} />
            {description && <meta property="og:description" content={description} />}
            {image && <meta property="og:image" content={image} />}
          </>
        )}
      </Head>
      <header className={h.top}>
        {home ? (
          <Link href={home} className={h.brand}>
            {company?.name}
          </Link>
        ) : (
          <span className={h.brand}>{company?.name}</span>
        )}
        {company?.phone && <a href={`tel:${company.phone}`}>{company.phone}</a>}
      </header>
      <main>{children}</main>
      {company && (
        <footer className={h.foot}>
          <strong>{company.name}</strong>
          <span>
            {company.phone && <a href={`tel:${company.phone}`}>{company.phone}</a>}
            {company.email && <a href={`mailto:${company.email}`}>{company.email}</a>}
          </span>
        </footer>
      )}
    </div>
  );
}

export function Img({ src, alt, eager }: { src?: string | null; alt: string; eager?: boolean }) {
  const [bad, setBad] = useState(false);
  if (!src || bad) return <span className={h.blank}>{alt || 'No photo yet'}</span>;
  return (
    <img
      src={src}
      alt={alt}
      loading={eager ? 'eager' : 'lazy'}
      referrerPolicy="no-referrer"
      onError={() => setBad(true)}
    />
  );
}

export function HomeTile({ home, currency, href }: { home: Shown; currency: string; href: string }) {
  return (
    <Link href={href} className={h.tile}>
      <span className={h.tilePhoto}>
        <Img src={home.photos[0]} alt={home.title} />
      </span>
      <span className={h.tileName}>{home.title}</span>
      <span>{placeText(home)}</span>
      <span className={h.quiet}>{factsLine(home)}</span>
      <span className={h.tilePrice}>{home.status === 'under_offer' ? 'Under offer' : priceText(home, currency)}</span>
    </Link>
  );
}

// Photos, full screen on request: arrow keys, swipe by scrolling, Escape closes
export function Gallery({ photos, title }: { photos: string[]; title: string }) {
  const [at, setAt] = useState<number | null>(null);
  const box = useRef<HTMLDialogElement>(null);
  const move = useCallback(
    (by: number) => setAt((n) => (n === null ? n : (n + by + photos.length) % photos.length)),
    [photos.length],
  );
  useEffect(() => {
    const d = box.current;
    if (at !== null && d && !d.open) d.showModal();
    if (at === null && d?.open) d.close();
  }, [at]);
  if (!photos.length) return null;
  return (
    <>
      <div className={`${h.gallery} ${photos.length < 3 ? h.one : ''}`}>
        {photos.slice(0, photos.length < 3 ? 1 : 3).map((p, i) => (
          <button key={p} type="button" onClick={() => setAt(i)} aria-label={`Open photo ${i + 1} of ${photos.length}`}>
            <Img src={p} alt={`${title}, photo ${i + 1}`} eager={i === 0} />
          </button>
        ))}
      </div>
      {photos.length > 1 && (
        <button type="button" className={h.textButton} onClick={() => setAt(0)}>
          See all {photos.length} photos
        </button>
      )}
      <dialog
        ref={box}
        className={h.viewer}
        aria-label={`Photos of ${title}`}
        onClose={() => setAt(null)}
        onKeyDown={(e) => {
          if (e.key === 'ArrowRight') move(1);
          if (e.key === 'ArrowLeft') move(-1);
        }}
      >
        {at !== null && (
          <>
            <img src={photos[at]} alt={`${title}, photo ${at + 1}`} referrerPolicy="no-referrer" />
            <div className={h.viewerBar}>
              <button type="button" onClick={() => move(-1)}>
                Previous
              </button>
              <span aria-live="polite">
                {at + 1} of {photos.length}
              </span>
              <button type="button" onClick={() => move(1)}>
                Next
              </button>
              <button type="button" onClick={() => setAt(null)}>
                Close
              </button>
            </div>
          </>
        )}
      </dialog>
    </>
  );
}

export function HomeDetails({ home, currency }: { home: Shown; currency: string }) {
  const facts: [string, ReactNode][] = [
    ['Bedrooms', home.bedrooms === 0 ? 'Studio' : home.bedrooms],
    ['Bathrooms', home.bathrooms && Number(home.bathrooms)],
    ['Parking', home.parking],
    ['Inside', areaText(home.area_sqm)],
    ['Plot', areaText(home.plot_sqm)],
    ['Floor', home.floor],
    ['Built', home.year_built],
    ['Furnishing', home.furnishing && FURNISHING[home.furnishing]],
    ['Tenure', home.tenure],
    ['Service charge a year', home.service_charge && wholeMoney(home.service_charge, currency)],
    ['Reference', home.number],
    ['Advertising permit', home.permit_number],
  ];
  const links: [string, string | null][] = [
    ['Film', home.film_url],
    ['Virtual tour', home.tour_url],
  ];
  return (
    <>
      {home.headline && <p className={h.lead}>{home.headline}</p>}
      {home.description && <p className={h.words}>{home.description}</p>}
      <dl className={h.facts}>
        {facts
          .filter(([, v]) => v !== null && v !== undefined && v !== '' && v !== 0)
          .map(([k, v]) => (
            <div key={k}>
              <dt>{k}</dt>
              <dd>{v}</dd>
            </div>
          ))}
      </dl>
      {home.features && home.features.length > 0 && (
        <>
          <h2>Features</h2>
          <ul className={h.features}>
            {home.features.map((x) => (
              <li key={x}>{x}</li>
            ))}
          </ul>
        </>
      )}
      {links.map(([name, link]) => {
        const player = playerUrl(link);
        return (
          link &&
          (player ? (
            <section key={name}>
              <h2>{name}</h2>
              <iframe
                className={h.player}
                src={player}
                title={`${name} of ${home.title}`}
                loading="lazy"
                allowFullScreen
                referrerPolicy="strict-origin-when-cross-origin"
              />
            </section>
          ) : (
            /^https:\/\//.test(link) && (
              <p key={name}>
                <a href={link} target="_blank" rel="noreferrer noopener">
                  Open the {name.toLowerCase()}
                </a>
              </p>
            )
          ))
        );
      })}
      {home.floor_plans && home.floor_plans.length > 0 && (
        <>
          <h2>Floor plans</h2>
          {home.floor_plans.map((p, i) => (
            <a key={p} href={p} target="_blank" rel="noreferrer noopener" className={h.plan}>
              <Img src={p} alt={`Floor plan ${i + 1}`} />
            </a>
          ))}
        </>
      )}
    </>
  );
}

export function Enquire({ company, home }: { company: SiteCompany; home?: Shown }) {
  const [f, setF] = useState({
    name: '',
    email: '',
    phone: '',
    message: '',
    wants_viewing: Boolean(home),
    website: '',
  });
  const [sent, setSent] = useState(false);
  // Before the page is ready, Send would reload it and lose the message
  const [ready, setReady] = useState(false);
  useEffect(() => setReady(true), []);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const chat = whatsappLink(
    company.whatsapp,
    home
      ? `Hello, I would like to know more about ${home.title} (ref ${home.number}).`
      : 'Hello, I am looking for a property.',
  );
  const send = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      setError('');
      try {
        await visit('property_site_enquire', { p_slug: company.slug, p_number: home?.number ?? null, p_data: f });
        setSent(true);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  if (sent)
    return (
      <div className={h.enquire} role="status">
        <h2>Thank you, {f.name.split(' ')[0]}</h2>
        <p>
          Your message is with {home?.agent || company.name}. They will reply by {f.phone ? 'phone' : 'email'}
          {f.phone && f.email ? ' or email' : ''}.
        </p>
      </div>
    );
  return (
    <form className={h.enquire} onSubmit={send} id="enquire">
      <h2>{home ? 'Ask about this home' : 'Tell us what you are looking for'}</h2>
      {home?.agent && <p className={h.quiet}>{home.agent} looks after this home.</p>}
      <label>
        Name
        <input
          required
          maxLength={120}
          autoComplete="name"
          value={f.name}
          onChange={(e) => setF({ ...f, name: e.target.value })}
        />
      </label>
      <label>
        Email
        <input
          type="email"
          required={!f.phone}
          autoComplete="email"
          value={f.email}
          onChange={(e) => setF({ ...f, email: e.target.value })}
        />
      </label>
      <label>
        Phone
        <input type="tel" autoComplete="tel" value={f.phone} onChange={(e) => setF({ ...f, phone: e.target.value })} />
      </label>
      <label>
        Message
        <textarea
          rows={4}
          maxLength={2000}
          value={f.message}
          onChange={(e) => setF({ ...f, message: e.target.value })}
        />
      </label>
      <label className={h.trap} aria-hidden="true">
        Leave this empty
        <input
          tabIndex={-1}
          autoComplete="off"
          value={f.website}
          onChange={(e) => setF({ ...f, website: e.target.value })}
        />
      </label>
      {home && (
        <label className={h.tick}>
          <input
            type="checkbox"
            checked={f.wants_viewing}
            onChange={(e) => setF({ ...f, wants_viewing: e.target.checked })}
          />{' '}
          I would like to see it
        </label>
      )}
      {error && (
        <p className={h.error} role="alert">
          {error}
        </p>
      )}
      <button className={h.main} disabled={busy || !ready}>
        {busy ? 'Sending…' : 'Send'}
      </button>
      {chat && (
        <a className={h.second} href={chat} target="_blank" rel="noreferrer noopener">
          Message us on WhatsApp
        </a>
      )}
    </form>
  );
}

export function Gone({ message, back }: { message: string; back?: string }) {
  return (
    <Frame title="Not available" secret>
      <section className={h.gone}>
        <h1>{message}</h1>
        {back ? (
          <p>
            <Link href={back}>See the other homes</Link>
          </p>
        ) : (
          <p>Ask the person who sent you the link for a new one.</p>
        )}
      </section>
    </Frame>
  );
}
