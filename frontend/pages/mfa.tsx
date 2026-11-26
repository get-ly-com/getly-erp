import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';

// Two-factor sign-in, outside the app shell so it can never be blocked by the rule it enforces.
// - Has a code set up but this sign-in hasn't used it: asks for the 6-digit code.
// - Has none yet: shows a QR code to scan with an authenticator app, then checks the first code.
// Signing out is always offered, and losing the phone is answered (an owner or admin can reset it).

type Mode = 'loading' | 'challenge' | 'enrol';
type Enrol = { factorId: string; qr: string; secret: string };

const safeNext = (value: unknown) => {
  const text = typeof value === 'string' ? value : '';
  return text.startsWith('/') && !text.startsWith('//') && !text.includes('\\') ? text : '/dashboard/today';
};

export default function TwoFactor() {
  const router = useRouter();
  const next = safeNext(router.query.next);
  const required = router.query.reason === 'required';
  const [mode, setMode] = useState<Mode>('loading');
  const [factorId, setFactorId] = useState('');
  const [enrol, setEnrol] = useState<Enrol | null>(null);
  const [code, setCode] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    if (!router.isReady) return;
    const auth = getSupabase().auth;
    (async () => {
      const { data: session } = await auth.getSession();
      if (!session.session) return router.replace('/login');
      const [{ data: factors, error: listError }, { data: level }] = await Promise.all([auth.mfa.listFactors(), auth.mfa.getAuthenticatorAssuranceLevel()]);
      if (listError) return setError(listError.message);
      const verified = (factors?.totp || []).filter((f) => f.status === 'verified');
      if (verified.length) {
        if (level?.currentLevel === 'aal2' && router.query.mode !== 'enrol') return router.replace(next);
        if (level?.currentLevel !== 'aal2') {
          setFactorId(verified[0].id);
          return setMode('challenge');
        }
      }
      // Clear half-finished set-ups from earlier visits, then start a fresh one
      for (const f of (factors?.all || []).filter((x) => x.factor_type === 'totp' && x.status !== 'verified')) {
        await auth.mfa.unenroll({ factorId: f.id }).catch(() => undefined);
      }
      const { data, error: enrolError } = await auth.mfa.enroll({ factorType: 'totp', friendlyName: `Authenticator ${new Date().toISOString().slice(0, 16).replace('T', ' ')}` });
      if (enrolError || !data) return setError(enrolError?.message || 'We couldn’t start the set-up. Please try again.');
      setEnrol({ factorId: data.id, qr: data.totp.qr_code, secret: data.totp.secret });
      setMode('enrol');
    })().catch((err) => setError(err?.message || 'Something went wrong. Please try again.'));
  }, [router.isReady]);

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    const id = mode === 'enrol' ? enrol?.factorId : factorId;
    if (!id) return;
    setBusy(true);
    setError('');
    const { error: verifyError } = await getSupabase().auth.mfa.challengeAndVerify({ factorId: id, code: code.replace(/\s+/g, '') });
    setBusy(false);
    if (verifyError) {
      setCode('');
      return setError(/invalid|expired/i.test(verifyError.message) ? 'That code didn’t match. Check the time on your phone is right and try the newest code.' : verifyError.message);
    }
    router.replace(next);
  };

  const signOut = async () => {
    await getSupabase().auth.signOut();
    router.replace('/login');
  };

  return (
    <div className="auth">
      <Head><title>Two-factor sign-in · Get-ly</title></Head>
      <h1>{mode === 'enrol' ? 'Set up two-factor sign-in' : 'Enter your code'}</h1>
      {mode === 'loading' && !error && <p className="muted">One moment…</p>}

      {mode === 'challenge' && (
        <p className="muted">Open your authenticator app and type the 6-digit code for Get-ly.</p>
      )}

      {mode === 'enrol' && enrol && (
        <>
          <p className="muted">
            {required ? 'Your company asks people in your role to use two-factor sign-in. ' : ''}
            Scan this with an authenticator app (Google Authenticator, Microsoft Authenticator, 1Password and others work), then type the code it shows.
          </p>
          <div style={{ display: 'grid', justifyItems: 'center', gap: 8, margin: '12px 0' }}>
            {/* The QR code is an SVG data address made by Supabase */}
            <img src={enrol.qr} alt="QR code to scan with your authenticator app" width={180} height={180} style={{ background: '#fff', borderRadius: 8, padding: 8 }} />
            <details>
              <summary className="muted small">Can’t scan it?</summary>
              <p className="small">Type this key into the app instead: <code style={{ wordBreak: 'break-all' }}>{enrol.secret}</code></p>
            </details>
          </div>
        </>
      )}

      {(mode === 'challenge' || (mode === 'enrol' && enrol)) && (
        <form onSubmit={submit}>
          <label>
            6-digit code
            <input required autoFocus inputMode="numeric" autoComplete="one-time-code" pattern="[0-9 ]{6,7}" maxLength={7}
              value={code} onChange={(e) => setCode(e.target.value)} />
          </label>
          <button className="primary" disabled={busy}>{mode === 'enrol' ? 'Turn on two-factor' : 'Continue'}</button>
        </form>
      )}

      {error && <p className="error">{error}</p>}
      {mode === 'challenge' && <p className="muted small">Lost your phone? Ask an owner or admin of your company to reset your two-factor in Team and settings, Security. Then sign in with your password and set it up again.</p>}
      <p><button className="link" onClick={signOut}>Sign out</button></p>
    </div>
  );
}
