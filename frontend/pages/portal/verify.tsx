import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useRef, useState } from 'react';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import pub from '@/styles/public.module.css';
import p from '@/styles/portal.module.css';

// Public: the one-time link from the sign-in email (or a staff preview). Swapped for a session
// cookie, then straight to the portal. The link is taken out of the address bar at once.
const TOKEN = /^[0-9a-f]{64}$/;

export default function PortalVerify() {
  const router = useRouter();
  const [error, setError] = useState('');
  const [key, setKey] = useState('');
  const done = useRef(false);

  useEffect(() => {
    if (!router.isReady || done.current) return;
    done.current = true;
    const token = typeof router.query.t === 'string' ? router.query.t : '';
    try { setKey(window.localStorage.getItem('getly-portal-key') || ''); } catch { setKey(''); }
    window.history.replaceState(null, '', '/portal/verify');
    if (!TOKEN.test(token)) { setError('This sign-in link is not valid. Ask for a new one.'); return; }
    fetch('/api/portal/session', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ token }) })
      .then(async (response) => {
        const result = await response.json().catch(() => null);
        if (!response.ok) throw new Error(result?.error || 'Something went wrong. Please try again.');
        try { if (result?.key) window.localStorage.setItem('getly-portal-key', result.key); } catch { /* not needed */ }
        router.replace('/portal/home');
      })
      .catch((err) => setError(err.message));
  }, [router.isReady]);

  return (
    <div className={pub.page}>
      <Head><title>Signing in</title><meta name="robots" content="noindex" /><meta name="referrer" content="no-referrer" /></Head>
      <div className={pub.narrow}>
        <div className={pub.panel}>
          {error ? (
            <div className={p.signin}>
              <div className="empty-state is-compact">
                <div className="empty-art" aria-hidden="true"><span className="empty-ring" /><Icon name="info" size={20} /></div>
                <h3>{error}</h3>
              </div>
              {key && <Link className="button primary" href={`/portal?c=${key}`}>Get a new link</Link>}
            </div>
          ) : (
            <div className={p.signin} role="status" aria-label="Signing in"><Skeleton width="40%" height={22} /><Skeleton height={14} /></div>
          )}
        </div>
      </div>
    </div>
  );
}
