import { useRouter } from 'next/router';
import { BrandLockup } from '@/components/BrandMark';
import { afterSignIn, signUpLanding } from '@/lib/landing';
import { refCode, startPath } from '@/lib/partnerRef';
import { FormEvent, useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';
import { companyHere } from '@/lib/appDomain';
import { isLeakedPassword, LEAKED_PASSWORD_MESSAGE } from '@/lib/leakedPassword';

type Mode = 'signin' | 'signup' | 'reset';

const SSO = process.env.NEXT_PUBLIC_ENABLE_SSO === 'true';

const TITLES = { signin: 'Sign in', signup: 'Create your account', reset: 'Reset your password' };

// Threat watch (migration 8600): note each sign-in attempt. Fire and forget, so it never slows or blocks sign-in.
const recordSignIn = (email: string, success: boolean, token?: string) => {
  fetch('/api/security/login-event', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', ...(token ? { Authorization: `Bearer ${token}` } : {}) },
    body: JSON.stringify({ email, success }),
    keepalive: true
  }).catch(() => undefined);
};

// Speed bump (migration 8765): too many wrong passwords from here stops this page for a while. Fails open.
const lockedMinutes = async (email: string): Promise<number | null> => {
  try {
    const r = await fetch('/api/security/login-check', {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ email })
    });
    const d = await r.json();
    return d?.locked ? Math.max(1, Number(d.minutes) || 15) : null;
  } catch { return null; }
};

// Password reset limit (migration 8766). Fails open.
const resetAllowed = async (email: string): Promise<boolean> => {
  try {
    const r = await fetch('/api/security/reset-check', {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ email })
    });
    return r.status !== 429 && (await r.json())?.allowed !== false;
  } catch { return true; }
};

export default function Login() {
  const router = useRouter();
  const [mode, setMode] = useState<Mode>('signin');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [error, setError] = useState('');
  useEffect(() => { if (router.query.sso_required === '1') setError('Your company requires single sign-on. Sign in with SSO.'); }, [router.query.sso_required]);
  const [notice, setNotice] = useState('');
  useEffect(() => {
    if (router.query.elsewhere === '1') setNotice('You were signed out here because you signed in on another device. Your company allows one sign-in at a time.');
  }, [router.query.elsewhere]);
  useEffect(() => {
    if (router.query.here === '1') setNotice('Sign in here. Your account also reaches other companies, so it can’t be used at one company’s own address.');
  }, [router.query.here]);
  const [busy, setBusy] = useState(false);
  // On a company's own address (migration 9060), say whose ErpJoy this is
  const [company, setCompany] = useState('');
  useEffect(() => { companyHere(window.location.host).then(setCompany); }, []);

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    setBusy(true);
    setError('');
    setNotice('');

    const auth = getSupabase().auth;
    const origin = window.location.origin;

    if (mode === 'reset') {
      if (!(await resetAllowed(email))) {
        setError('Too many reset emails. Check your inbox and spam folder, or try again in an hour.');
        setBusy(false);
        return;
      }
      const { error } = await auth.resetPasswordForEmail(email, { redirectTo: `${origin}/reset-password` });
      if (error) setError(error.message);
      else setNotice('If that email has an account, a reset link is on its way.');
    } else if (mode === 'signup') {
      const partner = refCode(router.query.ref);
      if (await isLeakedPassword(password)) { setError(LEAKED_PASSWORD_MESSAGE); setBusy(false); return; }
      const landing = signUpLanding(router.query.next, router.query.audit === '1');
      const { data, error } = await auth.signUp({
        email,
        password,
        options: { emailRedirectTo: `${origin}${landing}`, ...(partner ? { data: { partner_ref: partner } } : {}) }
      });
      if (error) setError(error.message);
      else if (data.session) router.push(landing === '/admin-invite' ? landing : startPath(partner, router.query.audit === '1'));
      else setNotice('Check your email to confirm your account, then sign in.');
    } else {
      if (SSO) {
        const { data: sso } = await getSupabase().schema('integrations').rpc('sso_lookup', { p_email: email });
        if ((sso as any)?.enforced) { setBusy(false); await ssoSignIn(); return; }
      }
      const wait = await lockedMinutes(email);
      if (wait) {
        setError(`Too many wrong passwords. Try again in ${wait} minute${wait === 1 ? '' : 's'}, or reset your password.`);
        setBusy(false);
        return;
      }
      const { data: signedIn, error } = await auth.signInWithPassword({ email, password });
      recordSignIn(email, !error, signedIn?.session?.access_token);
      if (error) setError(error.message);
      else {
        // Each person lands where their role starts; two-factor users give their code first
        // Someone with an account but no company yet, who came by a partner's link, keeps the partner's code
        const dest = await afterSignIn(router.query.next);
        router.push(dest === '/start' ? startPath(router.query.ref) : dest);
      }
    }

    setBusy(false);
  };

  // Links from erpjoy.com can open the form ready to create an account
  useEffect(() => {
    if (router.query.mode === 'signup') setMode('signup');
  }, [router.query.mode]);

  // Back from the identity provider: join the company that owns this email domain, then go in
  useEffect(() => {
    if (!SSO || router.query.sso !== '1') return;
    (async () => {
      const db = getSupabase();
      const { data } = await db.auth.getSession();
      if (!data.session) return;
      const { error } = await db.schema('integrations').rpc('sso_join');
      if (error) setError(error.message);
      router.replace(await afterSignIn(router.query.next));
    })();
  }, [router.query.sso]);

  const ssoSignIn = async () => {
    setError('');
    setNotice('');
    const domain = email.split('@')[1]?.trim().toLowerCase();
    if (!domain) { setError('Enter your work email first'); return; }
    setBusy(true);
    const { data, error } = await getSupabase().auth.signInWithSSO({ domain, options: { redirectTo: `${window.location.origin}/login?sso=1` } });
    setBusy(false);
    if (error || !data?.url) setError('Single sign-on isn’t set up for that email domain.');
    else window.location.assign(data.url);
  };

  const switchTo = (next: Mode) => {
    setMode(next);
    setError('');
    setNotice('');
  };

  return (
    <div className="auth">
      <BrandLockup href="https://erpjoy.com" className="login-brand" size={34} />
      <h1>{TITLES[mode]}</h1>
      {company && <p className="muted">for {company}</p>}
      <form onSubmit={submit}>
        <label>
          Email
          <input type="email" required autoComplete="email" value={email} onChange={(e) => setEmail(e.target.value)} />
        </label>
        {mode !== 'reset' && (
          <label>
            Password
            <input
              type="password"
              required
              minLength={8}
              autoComplete={mode === 'signup' ? 'new-password' : 'current-password'}
              value={password}
              onChange={(e) => setPassword(e.target.value)}
            />
          </label>
        )}
        <button className="primary" disabled={busy}>{TITLES[mode]}</button>
      </form>
      {SSO && mode === 'signin' && (
        <p><button className="link" type="button" disabled={busy} onClick={ssoSignIn}>Sign in with SSO</button></p>
      )}
      {error && <p className="error">{error}</p>}
      {notice && <p className="notice">{notice}</p>}
      <p>
        {mode === 'signin'
          ? <button className="link" onClick={() => switchTo('signup')}>Create an account</button>
          : <button className="link" onClick={() => switchTo('signin')}>Back to sign in</button>}
      </p>
      {mode === 'signin' && (
        <p><button className="link" onClick={() => switchTo('reset')}>Forgot your password?</button></p>
      )}
      {mode === 'signin' && (
        <p className="muted small">Customer or supplier? Use the sign-in link your company sent you. You don&apos;t need a password.</p>
      )}
    </div>
  );
}
