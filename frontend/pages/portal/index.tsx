import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { getSupabase } from '@/lib/supabase';
import pub from '@/styles/public.module.css';
import p from '@/styles/portal.module.css';

// Public: a company's portal sign-in, at /portal?c=<company key>. No password: we email a link.
const KEY = /^[a-z0-9-]{4,64}$/;

export default function PortalSignIn() {
  const router = useRouter();
  const key = typeof router.query.c === 'string' ? router.query.c : '';
  const [company, setCompany] = useState<{ company: string; welcome: string | null; is_demo: boolean } | null>(null);
  const [missing, setMissing] = useState('');
  const [email, setEmail] = useState('');
  const [sent, setSent] = useState<{ demo: boolean } | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    if (!router.isReady) return;
    let saved = '';
    try { saved = window.localStorage.getItem('getly-portal-key') || ''; } catch { saved = ''; }
    const use = key || saved;
    if (!KEY.test(use)) { setMissing('Use the portal link the company sent you.'); return; }
    if (!key) { router.replace(`/portal?c=${use}`); return; }
    // Already signed in? Go straight in.
    fetch('/api/portal/session', { cache: 'no-store' }).then((r) => (r.ok ? router.replace('/portal/home') : null)).catch(() => null);
    getSupabase().schema('marketing').rpc('portal_company', { p_key: key }).then(({ data, error: err }) => {
      if (err) setMissing(err.code === 'P0001' ? err.message : 'Something went wrong. Please try again.');
      else setCompany(data as any);
    });
  }, [router.isReady, key]);

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true);
    setError('');
    try {
      const response = await fetch('/api/portal/link', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ key, email }) });
      const result = await response.json().catch(() => null);
      if (!response.ok) throw new Error(result?.error || 'Something went wrong. Please try again.');
      try { window.localStorage.setItem('getly-portal-key', key); } catch { /* not needed */ }
      setSent({ demo: Boolean(result?.demo) });
    } catch (err: any) {
      setError(err.message);
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className={pub.page}>
      <Head><title>{company ? `Sign in | ${company.company}` : 'Sign in'}</title><meta name="robots" content="noindex" /></Head>
      <div className={pub.narrow}>
        {missing ? (
          <div className={`${pub.panel} ${pub.message}`}>
            <div className="empty-state is-compact">
              <div className="empty-art" aria-hidden="true"><span className="empty-ring" /><Icon name="info" size={20} /></div>
              <h3>{missing}</h3>
              <p>It ends in /portal?c= followed by the company’s code.</p>
            </div>
          </div>
        ) : !company ? (
          <div className={pub.panel}><div className={p.signin}><Skeleton width="50%" height={24} /><Skeleton height={14} /><Skeleton height={44} radius={10} /></div></div>
        ) : (
          <>
            <div className={pub.brand}>
              <div className={pub.logo} aria-hidden="true">{company.company.trim().charAt(0).toUpperCase()}</div>
              <div><div className={pub.brandName}>{company.company}</div><div className={pub.brandLine}>Customer and supplier portal</div></div>
            </div>
            <div className={pub.panel}>
              {sent ? (
                <div className={p.signin} role="status">
                  <h1>Check your email</h1>
                  {sent.demo
                    ? <p>This is a demo company, so no email is sent. In the app, open Marketing, then Customer portal, and use View as.</p>
                    : <p>If {email} has access, a sign-in link is on its way. It works once and expires in 15 minutes. Nothing there? Check spam, or ask {company.company} to add you.</p>}
                  <button type="button" onClick={() => setSent(null)}>Use a different email</button>
                </div>
              ) : (
                <form className={p.signin} onSubmit={submit}>
                  <h1>Sign in</h1>
                  <p>{company.welcome || `See your account with ${company.company}.`}</p>
                  <label style={{ display: 'grid', gap: 6, fontSize: 'var(--text-sm)' }}>Your email
                    <input type="email" required autoComplete="email" maxLength={254} value={email} onChange={(e) => setEmail(e.target.value)} />
                  </label>
                  {error && <p className="error">{error}</p>}
                  <button className="primary" disabled={busy}>{busy ? 'Sending…' : 'Email me a sign-in link'}</button>
                  <p className="small">No password needed. We’ll email you a link that signs you in.</p>
                </form>
              )}
            </div>
          </>
        )}
      </div>
    </div>
  );
}
