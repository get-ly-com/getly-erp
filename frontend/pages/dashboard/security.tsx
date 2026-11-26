import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import DeleteAccountCard from '@/components/DeleteAccountCard';
import EmptyState from '@/components/EmptyState';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/access.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Two-step sign-in for the signed-in person: set up an authenticator app, and verify a code for this session.
// Companies can require this for chosen roles on the Access page; until you verify, those roles are blocked.
export default function Security() {
  return <AppShell><SecurityApp /></AppShell>;
}

type Factor = { id: string; friendly_name?: string; status: string; created_at?: string };

function SecurityApp() {
  const [factors, setFactors] = useState<Factor[] | null>(null);
  const [level, setLevel] = useState<{ current: string; next: string } | null>(null);
  const [setup, setSetup] = useState<{ id: string; qr: string; secret: string } | null>(null);
  const [code, setCode] = useState('');
  const [failed, setFailed] = useState('');
  const { busy, run: once } = useSubmit();

  const load = async () => {
    const auth = getSupabase().auth;
    const [list, aal] = await Promise.all([auth.mfa.listFactors(), auth.mfa.getAuthenticatorAssuranceLevel()]);
    if (list.error) throw list.error;
    setFactors([...(list.data?.totp || []), ...((list.data as any)?.all || []).filter((f: Factor & { factor_type?: string }) => f.factor_type === 'totp' && f.status !== 'verified')]
      .filter((f: Factor, i: number, all: Factor[]) => all.findIndex((x) => x.id === f.id) === i));
    setLevel({ current: aal.data?.currentLevel || 'aal1', next: aal.data?.nextLevel || 'aal1' });
  };
  const retry = () => { setFailed(''); load().catch((err) => setFailed(err.message || 'Security settings didn’t load.')); };
  useEffect(retry, []);

  const run = (action: () => Promise<unknown>, done?: string) => once(async () => {
    try {
      await action();
      if (done) toast.success(done);
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const start = () => run(async () => {
    // Remove any half-finished set-up first, so enrolling again never fails with "already exists"
    for (const f of (factors || []).filter((x) => x.status !== 'verified')) await getSupabase().auth.mfa.unenroll({ factorId: f.id });
    const { data, error } = await getSupabase().auth.mfa.enroll({ factorType: 'totp', friendlyName: `Authenticator ${new Date().toISOString().slice(0, 10)}` });
    if (error) throw error;
    setSetup({ id: data.id, qr: data.totp.qr_code, secret: data.totp.secret });
  });

  const verify = (factorId: string, done: string) => (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      const { error } = await getSupabase().auth.mfa.challengeAndVerify({ factorId, code: code.trim() });
      if (error) throw error;
      setSetup(null);
      setCode('');
    }, done);
  };

  const remove = async (f: Factor) => {
    if (!(await confirmDialog('Remove this authenticator? Roles that require two-step sign-in will be blocked until you set up another.'))) return;
    run(async () => {
      const { error } = await getSupabase().auth.mfa.unenroll({ factorId: f.id });
      if (error) throw error;
    }, 'Authenticator removed');
  };

  if (failed && (!factors || !level)) {
    return (
      <div className="stack">
        <div className="page-head"><div><h1>Security</h1></div></div>
        <ErrorNotice title="Security settings didn’t load" message={failed} onRetry={retry} />
      </div>
    );
  }
  if (!factors || !level) {
    return <div className="stack" role="status" aria-label="Loading security"><Skeleton width={200} height={28} /><SkeletonStats count={2} /><Skeleton width="100%" height={160} /></div>;
  }
  const verified = factors.filter((f) => f.status === 'verified');

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Security</h1>
          <p className="muted">Two-step sign-in adds a 6-digit code from an authenticator app (Google Authenticator, Microsoft Authenticator, 1Password, Authy).</p>
        </div>
        <span className={`badge ${level.current === 'aal2' ? 'approved' : 'pending'}`}>
          {level.current === 'aal2' ? 'This session is verified' : verified.length ? 'Verify this session' : 'Two-step is off'}
        </span>
      </div>

      <div className="stats" aria-live="polite">
        <div className="card"><div className="stat-label">Authenticator apps</div><div className="stat-value">{verified.length}</div></div>
        <div className="card"><div className="stat-label">This session</div><div className="stat-value">{level.current === 'aal2' ? 'Verified' : 'Not verified'}</div></div>
      </div>

      <div className="card">
        {verified.length > 0 && level.current !== 'aal2' && (
          <div className={a.section}>
            <h2>Verify this session</h2>
            <p className="muted">Enter the current code from your authenticator app. Roles that require two-step sign-in are blocked until you do.</p>
            <form onSubmit={verify(verified[0].id, 'Session verified')} className={a.row}>
              <label>6-digit code<input required inputMode="numeric" autoComplete="one-time-code" pattern="[0-9]{6}" maxLength={6} value={code} onChange={(e) => setCode(e.target.value)} /></label>
              <button className="primary" disabled={busy}>Verify</button>
            </form>
          </div>
        )}

        <div className={a.section}>
          <h2>Authenticator apps</h2>
          {verified.length === 0 && !setup && <p className="muted">None set up yet. It takes about a minute and keeps your account safe even if your password leaks.</p>}
          {verified.map((f) => (
            <div key={f.id} className={a.rule}>
              <span className="badge approved">active</span><strong>{f.friendly_name || 'Authenticator'}</strong>
              <button className="small ghost danger" disabled={busy} onClick={() => remove(f)}>Remove</button>
            </div>
          ))}
          {!setup && <div><button className="primary" disabled={busy} onClick={start}>{verified.length ? 'Add another app' : 'Set up two-step sign-in'}</button></div>}
        </div>

        {setup && (
          <div className={a.section}>
            <h2>Scan, then confirm</h2>
            <p className="muted">1. Scan this code with your authenticator app. 2. Type the 6-digit code it shows.</p>
            {/* eslint-disable-next-line @next/next/no-img-element */}
            <img src={setup.qr} alt="Authenticator QR code" width={180} height={180} className={a.qr} />
            <p className="muted">Can&apos;t scan? Enter this key by hand: <code>{setup.secret}</code></p>
            <form onSubmit={verify(setup.id, 'Two-step sign-in is on')} className={a.row}>
              <label>6-digit code<input required inputMode="numeric" autoComplete="one-time-code" pattern="[0-9]{6}" maxLength={6} value={code} onChange={(e) => setCode(e.target.value)} /></label>
              <button className="primary" disabled={busy}>Turn on</button>
              <button type="button" className="ghost" disabled={busy} onClick={() => run(async () => {
                await getSupabase().auth.mfa.unenroll({ factorId: setup.id });
                setSetup(null);
                setCode('');
              })}>Cancel</button>
            </form>
          </div>
        )}
      </div>
      <DeleteAccountCard />
    </div>
  );
}
