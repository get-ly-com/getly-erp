import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { Frame, Gallery, Gone, HomeDetails, styles as h } from '@/components/property/PublicKit';
import { Shown, SiteCompany, placeText, priceText } from '@/lib/property';
import { visit } from '@/lib/propertySite';
import useSubmit from '@/lib/useSubmit';

// One client's private page. The link is the key: it is never indexed, and the page is drawn in the browser only.
type Home = Shown & { answer: 'yes' | 'no' | null; comment: string | null };
type Page = {
  company: SiteCompany;
  title: string;
  message: string | null;
  for: string;
  expires_on: string;
  from: { name: string | null };
  homes: Home[];
};

export default function PrivateCollection() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [page, setPage] = useState<Page | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    if (token) visit<Page>('property_private_open', { p_link: token }).then(setPage, (err) => setError(err.message));
  }, [token]);
  if (error) return <Gone message={error} />;
  if (!page)
    return (
      <Frame title="Private collection" secret>
        <p className={h.none} role="status">
          Opening your collection…
        </p>
      </Frame>
    );
  const until = new Date(`${page.expires_on}T12:00`).toLocaleDateString('en-GB', {
    day: 'numeric',
    month: 'long',
    year: 'numeric',
  });
  return (
    <Frame company={page.company} title={page.title} secret>
      <section className={h.opening}>
        <p className={h.quiet}>For {page.for}</p>
        <h1>{page.title}</h1>
        {page.message && <p className={h.words}>{page.message}</p>}
        <p className={h.quiet}>
          {page.from.name ? `From ${page.from.name}. ` : ''}This page closes after {until}. Please don’t pass the link
          on.
        </p>
      </section>
      {page.homes.length === 0 && <p className={h.none}>These homes are no longer available.</p>}
      {page.homes.map((home) => (
        <article key={home.id} className={`${h.section} ${h.privateHome}`}>
          <Gallery photos={home.photos} title={home.title} />
          <div className={h.split}>
            <div>
              <p className={h.quiet}>{placeText(home)}</p>
              <h2 className={h.bigName}>{home.title}</h2>
              <p className={h.price}>{priceText(home, page.company.currency)}</p>
              <HomeDetails home={home} currency={page.company.currency} />
            </div>
            <aside>
              <Answer token={token} home={home} />
            </aside>
          </div>
        </article>
      ))}
    </Frame>
  );
}

function Answer({ token, home }: { token: string; home: Home }) {
  const [answer, setAnswer] = useState(home.answer);
  const [comment, setComment] = useState(home.comment || '');
  const [error, setError] = useState('');
  const [saved, setSaved] = useState(false);
  const { busy, run } = useSubmit();
  const send = (next: 'yes' | 'no') =>
    run(async () => {
      setError('');
      try {
        await visit('property_private_answer', {
          p_link: token,
          p_listing: home.id,
          p_answer: next,
          p_comment: comment || null,
        });
        setAnswer(next);
        setSaved(true);
      } catch (err: any) {
        setError(err.message);
      }
    });
  return (
    <div className={h.enquire}>
      <h2>Would you like to see it?</h2>
      <label>
        Anything to add
        <textarea
          rows={3}
          maxLength={1000}
          value={comment}
          onChange={(e) => {
            setComment(e.target.value);
            setSaved(false);
          }}
        />
      </label>
      <button
        type="button"
        className={h.main}
        aria-pressed={answer === 'yes'}
        disabled={busy}
        onClick={() => send('yes')}
      >
        Yes, arrange a viewing
      </button>
      <button
        type="button"
        className={h.second}
        aria-pressed={answer === 'no'}
        disabled={busy}
        onClick={() => send('no')}
      >
        Not for me
      </button>
      <p role="status">
        {saved || answer
          ? answer === 'yes'
            ? 'You said yes. We will call to arrange it.'
            : 'You said this one isn’t for you.'
          : ''}
      </p>
      {error && (
        <p className={h.error} role="alert">
          {error}
        </p>
      )}
    </div>
  );
}
