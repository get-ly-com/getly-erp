import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { getSupabase } from '@/lib/supabase';
import p from '@/styles/public.module.css';

// Public: the unsubscribe link in every marketing email. One click to confirm, nothing else asked.
const TOKEN = /^[0-9a-f]{32}$/;

export default function Unsubscribe() {
  const router = useRouter();
  const token = typeof router.query.t === 'string' ? router.query.t : '';
  const [info, setInfo] = useState<{ company: string; email: string; done: boolean } | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    if (!router.isReady) return;
    if (!TOKEN.test(token)) { setError('This unsubscribe link is not valid'); return; }
    getSupabase().schema('marketing').rpc('unsubscribe_info', { p_token: token }).then(({ data, error: err }) => {
      if (err) setError(err.code === 'P0001' ? err.message : 'Something went wrong. Please try again.');
      else setInfo(data as any);
    });
  }, [router.isReady, token]);

  const confirm = async () => {
    setBusy(true);
    const { error: err } = await getSupabase().schema('marketing').rpc('unsubscribe', { p_token: token });
    setBusy(false);
    if (err) setError(err.code === 'P0001' ? err.message : 'Something went wrong. Please try again.');
    else setInfo((now) => (now ? { ...now, done: true } : now));
  };

  return (
    <div className={p.page}>
      <Head><title>Unsubscribe</title><meta name="robots" content="noindex" /></Head>
      <div className={p.narrow}>
        <div className={`${p.panel} ${p.message}`}>
          {error ? (
            <div className="empty-state is-compact">
              <div className="empty-art" aria-hidden="true"><span className="empty-ring" /><Icon name="info" size={20} /></div>
              <h3>{error}</h3>
              <p>The email it came from may be old. Reply to that email and ask to be taken off the list.</p>
            </div>
          ) : !info ? (
            <div style={{ display: 'grid', gap: 12 }}><Skeleton width="60%" height={22} /><Skeleton height={14} /><Skeleton height={44} radius={10} /></div>
          ) : info.done ? (
            <div className="empty-state is-compact tone-done">
              <div className="empty-art" aria-hidden="true"><span className="empty-ring" /><Icon name="check" size={20} /></div>
              <h3>You’re unsubscribed</h3>
              <p>{info.company} won’t send marketing emails to {info.email} again. You may still get emails about orders or invoices.</p>
            </div>
          ) : (
            <div style={{ display: 'grid', gap: 14, textAlign: 'center' }}>
              <h1 style={{ fontSize: 'var(--text-2xl)', margin: 0 }}>Stop marketing emails from {info.company}?</h1>
              <p className="muted" style={{ margin: 0 }}>We’ll stop sending them to {info.email}.</p>
              <button className="primary" onClick={confirm} disabled={busy} style={{ minHeight: 44 }}>Unsubscribe</button>
              <a href={`/lp/preferences?t=${token}`} className="muted small">Or choose which emails you get</a>
            </div>
          )}
        </div>
      </div>
    </div>
  );
}
