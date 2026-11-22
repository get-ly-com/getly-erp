import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { getSupabase } from '@/lib/supabase';
import p from '@/styles/public.module.css';

// Public: the email preference page, opened from the unsubscribe link in any marketing email.
// People keep the topics they want (marketing.preferences_info / preferences_save, migration 911).
const TOKEN = /^[0-9a-f]{32}$/;

type Topic = { id: string; name: string; description: string | null; subscribed: boolean };
type Info = { company: string; email: string; unsubscribed: boolean; bounced: boolean; this_topic: string | null; topics: Topic[] };

export default function Preferences() {
  const router = useRouter();
  const token = typeof router.query.t === 'string' ? router.query.t : '';
  const [info, setInfo] = useState<Info | null>(null);
  const [picked, setPicked] = useState<Record<string, boolean>>({});
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [saved, setSaved] = useState(false);

  const take = (d: Info) => {
    setInfo(d);
    setPicked(Object.fromEntries(d.topics.map((t) => [t.id, t.subscribed])));
  };

  useEffect(() => {
    if (!router.isReady) return;
    if (!TOKEN.test(token)) { setError('This link is not valid'); return; }
    getSupabase().schema('marketing').rpc('preferences_info', { p_token: token }).then(({ data, error: err }) => {
      if (err) setError(err.code === 'P0001' ? err.message : 'Something went wrong. Please try again.');
      else take(data as Info);
    });
  }, [router.isReady, token]);

  const save = async (resubscribe: boolean) => {
    if (!info) return;
    setBusy(true);
    const keep = info.topics.filter((t) => picked[t.id]).map((t) => t.id);
    const { data, error: err } = await getSupabase().schema('marketing').rpc('preferences_save', {
      p_token: token, p_data: { topics: keep, resubscribe }
    });
    setBusy(false);
    if (err) { setError(err.code === 'P0001' ? err.message : 'Something went wrong. Please try again.'); return; }
    take(data as Info);
    setSaved(true);
  };

  return (
    <div className={p.page}>
      <Head><title>Email preferences</title><meta name="robots" content="noindex" /></Head>
      <div className={p.narrow}>
        <div className={`${p.panel} ${p.message}`}>
          {error ? (
            <div className="empty-state is-compact">
              <div className="empty-art" aria-hidden="true"><span className="empty-ring" /><Icon name="info" size={20} /></div>
              <h3>{error}</h3>
              <p>The email it came from may be old. Reply to that email and ask to change what you get.</p>
            </div>
          ) : !info ? (
            <div style={{ display: 'grid', gap: 12 }}><Skeleton width="60%" height={22} /><Skeleton height={14} /><Skeleton height={44} radius={10} /></div>
          ) : (
            <div style={{ display: 'grid', gap: 16 }}>
              <div style={{ textAlign: 'center' }}>
                <h1 style={{ fontSize: 'var(--text-2xl)', margin: 0 }}>Emails from {info.company}</h1>
                <p className="muted" style={{ margin: '4px 0 0' }}>Choose what reaches {info.email}.</p>
              </div>

              {info.bounced ? (
                <p className="muted" style={{ margin: 0, textAlign: 'center' }}>Emails to this address bounced, so {info.company} isn’t sending to it.</p>
              ) : info.unsubscribed ? (
                <div style={{ display: 'grid', gap: 10, textAlign: 'center' }}>
                  <p style={{ margin: 0 }}>You’re unsubscribed from all marketing emails.</p>
                  {info.topics.length > 0 && <p className="muted small" style={{ margin: 0 }}>Pick the topics you want below and subscribe again.</p>}
                </div>
              ) : null}

              {!info.bounced && info.topics.length > 0 && (
                <fieldset style={{ border: 0, margin: 0, padding: 0, display: 'grid', gap: 10 }}>
                  <legend className="sr-only">Topics</legend>
                  {info.topics.map((t) => (
                    <label key={t.id} style={{ display: 'flex', gap: 12, alignItems: 'flex-start', fontWeight: 400, minHeight: 44, cursor: 'pointer' }}>
                      <input type="checkbox" style={{ width: 'auto', marginTop: 3 }} checked={!!picked[t.id]} disabled={busy}
                        onChange={(e) => { setPicked({ ...picked, [t.id]: e.target.checked }); setSaved(false); }} />
                      <span>
                        <strong>{t.name}</strong>{t.id === info.this_topic ? <span className="muted small"> (the email you came from)</span> : null}
                        {t.description && <span className="muted small" style={{ display: 'block' }}>{t.description}</span>}
                      </span>
                    </label>
                  ))}
                </fieldset>
              )}

              {!info.bounced && (
                <div style={{ display: 'grid', gap: 10 }}>
                  {info.unsubscribed ? (
                    <button className="primary" onClick={() => save(true)} disabled={busy} style={{ minHeight: 44 }}>{busy ? 'Saving…' : 'Subscribe again'}</button>
                  ) : info.topics.length > 0 ? (
                    <button className="primary" onClick={() => save(false)} disabled={busy} style={{ minHeight: 44 }}>{busy ? 'Saving…' : 'Save my choices'}</button>
                  ) : null}
                  {saved && <p role="status" style={{ margin: 0, textAlign: 'center' }}>Saved. Thanks for letting us know.</p>}
                  {!info.unsubscribed && (
                    <Link href={`/lp/unsubscribe?t=${token}`} className="muted small" style={{ textAlign: 'center' }}>Unsubscribe from all marketing emails</Link>
                  )}
                </div>
              )}
              <p className="muted small" style={{ margin: 0, textAlign: 'center' }}>You may still get emails about orders, bookings or invoices.</p>
            </div>
          )}
        </div>
      </div>
    </div>
  );
}
