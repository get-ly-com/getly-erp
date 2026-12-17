import { useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { rpc } from '@/lib/db';
import { shortUrl } from '@/lib/visitorTracking';

// A contact's recent website page views (migration 8453). Shows nothing but a short line until the contact has
// been identified on the company's website through a form or the website chat.

type View = { url: string; title: string | null; referrer_host: string | null; utm_source: string | null;
  utm_medium: string | null; utm_campaign: string | null; viewed_at: string };
type Data = { total: number; first_seen: string | null; views: View[] };

const when = (iso: string) => new Date(iso).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });

export default function ContactPageViews({ contactId, limit = 25 }: { contactId: string; limit?: number }) {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('crm', 'track_contact_views', { p_contact: contactId, p_limit: limit })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [contactId, limit]);
  useEffect(() => { load(); }, [load]);

  return (
    <section className="card stack">
      <h3>Website visits</h3>
      {error ? <ErrorNotice title="Website visits didn’t load" message={error} onRetry={load} />
        : !data ? <p className="muted small">Loading…</p>
          : data.views.length === 0 ? (
            <p className="muted small">No website visits yet. They show here once this person fills in a form or chats on your
              website, if website tracking is switched on.</p>
          ) : (
            <>
              <p className="muted small">
                {data.total} page {data.total === 1 ? 'view' : 'views'}
                {data.first_seen ? `, first seen ${when(data.first_seen)}` : ''}.
                {data.total > data.views.length ? ` Showing the latest ${data.views.length}.` : ''}
              </p>
              <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0, gap: 6 }}>
                {data.views.map((v, i) => {
                  const source = [v.utm_source, v.utm_medium, v.utm_campaign].filter(Boolean).join(' / ') || v.referrer_host;
                  return (
                    <li key={`${v.viewed_at}-${i}`}>
                      <a href={v.url} target="_blank" rel="noopener noreferrer nofollow">{v.title || shortUrl(v.url)}</a>
                      <div className="muted small">{when(v.viewed_at)}{v.title ? ` · ${shortUrl(v.url)}` : ''}{source ? ` · from ${source}` : ''}</div>
                    </li>
                  );
                })}
              </ul>
            </>
          )}
    </section>
  );
}
