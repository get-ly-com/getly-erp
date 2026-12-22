import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useRef, useState } from 'react';
import { BrandMark } from '@/components/BrandMark';
import Skeleton from '@/components/Skeleton';
import { rememberCompany } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';
import { guestSession } from '@/lib/tempAccess';
import s from '@/styles/tempAccess.module.css';

// Where a temporary access link lands: /temp-access#<secret>. Asks for the PIN when there is one, signs the visitor
// in as that link's own guest, and opens the first area.
type Answer = { ok: boolean; why?: string; minutes?: number; left?: number; email?: string; password?: string; tenant?: string; area?: string };
type View = 'loading' | 'signed-in' | 'pin' | 'message';

const SAY: Record<string, [string, string]> = {
  unknown: ['This link doesn’t work', 'Check that you copied all of it, or ask for a new one.'],
  expired: ['This link has expired', 'Ask the person who sent it if you need more time.'],
  revoked: ['This link was ended', 'Ask the person who sent it for a new one.'],
  declined: ['This link was turned down', 'The company didn’t approve it.'],
  pending: ['Not approved yet', 'The company still has to approve this link. Try again later.'],
  unvouched: ['This link is paused', 'Ask the company for a new one.'],
  off: ['This link is paused', 'Temporary access is switched off for now. Try again later.'],
  pin_blocked: ['Too many wrong PINs', 'This link is locked. Ask the person who sent it for a new PIN.'],
  left: ['You’ve left', 'Open your link again to come back while it’s still on.'],
  failed: ['We couldn’t open your link', 'Check your connection and try again.']
};

export default function TempAccess() {
  const router = useRouter();
  const token = useRef('');
  const [view, setView] = useState<View>('loading');
  const [message, setMessage] = useState('unknown');
  const [who, setWho] = useState('');
  const [pin, setPin] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  const say = (why: string) => { setMessage(SAY[why] ? why : 'failed'); setView('message'); };

  const open = useCallback(async (code: string | null) => {
    setBusy(true);
    setError('');
    const db = getSupabase();
    try {
      // An older link's sign-in in this browser would be refused, so it goes first
      if (await guestSession()) await db.auth.signOut({ scope: 'local' });
      const { data, error: failed } = await db.schema('public').rpc('temp_access_open', { p_token: token.current, p_pin: code });
      if (failed) { say('failed'); return; }
      const a = data as Answer;
      if (!a.ok) {
        if (a.why === 'pin') setView('pin');
        else if (a.why === 'pin_wrong') { setError(`That PIN isn’t right. ${a.left} ${a.left === 1 ? 'try' : 'tries'} left.`); setPin(''); setView('pin'); }
        else if (a.why === 'pin_wait') { setError(`Too many wrong PINs. Try again in ${a.minutes} min.`); setPin(''); setView('pin'); }
        else say(a.why || 'failed');
        return;
      }
      const { error: refused } = await db.auth.signInWithPassword({ email: a.email as string, password: a.password as string });
      if (refused) { say('failed'); return; }
      await db.schema('public').rpc('temp_access_started');   // the one-use password stops working
      rememberCompany(a.tenant as string);
      try { sessionStorage.clear(); } catch { /* storage blocked: nothing kept */ }
      window.location.replace(`/dashboard/${a.area}`);   // every area opens at /dashboard/<its key>
    } catch { say('failed'); } finally { setBusy(false); }
  }, []);

  const started = useRef(false);
  useEffect(() => {
    if (started.current) return;   // the secret is taken out of the address on the first run
    started.current = true;
    if (new URLSearchParams(window.location.search).has('left')) { say('left'); return; }
    token.current = window.location.hash.slice(1);
    // Out of the address bar, history and screenshots
    window.history.replaceState(null, '', '/temp-access');
    if (!/^[0-9a-f]{64}$/.test(token.current)) { say('unknown'); return; }
    getSupabase().auth.getSession().then(({ data }) => {
      const user = data.session?.user;
      if (user && !(user.app_metadata as any)?.temp_access) { setWho(user.email || 'your own account'); setView('signed-in'); return; }
      open(null);
    }, () => say('failed'));
  }, [open]);

  // The router remembers the address it started with and puts it back when it is ready, so it has to forget the secret too
  useEffect(() => {
    if (router.isReady && router.asPath.includes('#')) router.replace('/temp-access', undefined, { shallow: true }).catch(() => undefined);
  }, [router, router.isReady, router.asPath]);

  const submit = (e: FormEvent) => { e.preventDefault(); if (!busy) open(pin); };

  return (
    <div className="auth">
      <Head><title>Temporary access • ErpJoy</title><meta name="robots" content="noindex" /><meta name="referrer" content="no-referrer" /></Head>
      <div className="card auth-card">
        <BrandMark size={28} />
        {view === 'loading' && <div role="status" aria-label="Opening your link"><Skeleton height={22} /></div>}
        {view === 'signed-in' && (
          <>
            <h1>Open this link?</h1>
            <p className="muted">You&apos;re signed in as {who}. Opening the link signs you out here. To keep your own sign-in, open the link in a private window.</p>
            <div className="form-actions"><button className="primary" disabled={busy} onClick={() => open(null)}>Open the link</button></div>
          </>
        )}
        {view === 'pin' && (
          <>
            <h1>Enter your PIN</h1>
            <p className="muted">The person who sent you this link also has a PIN for you.</p>
            <form onSubmit={submit}>
              <input autoFocus className={s.pin} aria-label="PIN" inputMode="numeric" autoComplete="one-time-code" pattern="[0-9]{4,8}" title="4 to 8 digits" maxLength={8} required
                value={pin} onChange={(e) => setPin(e.target.value.replace(/\D/g, ''))} />
              {error && <p className="error" role="alert">{error}</p>}
              <button type="submit" className="primary" disabled={busy || pin.length < 4}>{busy ? 'Checking…' : 'Continue'}</button>
            </form>
          </>
        )}
        {view === 'message' && <><h1>{SAY[message][0]}</h1><p className="muted">{SAY[message][1]}</p></>}
      </div>
    </div>
  );
}
