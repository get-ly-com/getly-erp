import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useState } from 'react';
import { type MyInvite, ROLES, teamApi } from '@/lib/adminTeam';
import { formatDate } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';

const HERE = '/admin-invite';

// Where an invited person accepts a place on ErpJoy's admin team. Outside the app shell: they may have no company.
// The database checks that this is their confirmed address and that they signed in with two steps.
export default function AdminInvite() {
  const router = useRouter();
  const [email, setEmail] = useState('');
  const [invite, setInvite] = useState<MyInvite | null | undefined>(undefined);
  const [twoStep, setTwoStep] = useState(false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    setError('');
    try {
      const { auth } = getSupabase();
      const { data } = await auth.getSession();
      if (!data.session) { router.replace(`/login?next=${encodeURIComponent(HERE)}`); return; }
      setEmail(data.session.user.email || '');
      const [{ data: level }, mine] = await Promise.all([auth.mfa.getAuthenticatorAssuranceLevel(), teamApi.myInvite()]);
      setTwoStep(level?.currentLevel === 'aal2');
      setInvite(mine);
    } catch (err: any) {
      setError(err?.message || 'Something went wrong. Please try again.');
    }
  }, [router]);
  useEffect(() => { if (router.isReady) load(); }, [router.isReady]);   // eslint-disable-line react-hooks/exhaustive-deps

  const accept = (id: string) => run(async () => {
    setError('');
    try {
      await teamApi.accept(id);
      window.location.assign('/dashboard/platform');
    } catch (err: any) {
      setError(err?.message || 'We couldn’t accept it. Please try again.');
    }
  });
  const signOut = async () => { await getSupabase().auth.signOut(); router.replace(`/login?next=${encodeURIComponent(HERE)}`); };

  return (
    <div className="auth">
      <Head><title>Admin team invitation · ErpJoy</title></Head>
      <h1>ErpJoy admin team</h1>
      {invite === undefined && !error && <p className="muted" role="status">One moment…</p>}
      {invite === null && (
        <p className="muted">There is no open invitation for {email}. If you were invited with another address, sign out and sign in with that one. Invitations end after 3 days. Already accepted? <Link href="/dashboard/platform">Open the admin panel</Link>.</p>
      )}
      {invite && (
        <>
          <p>You are invited as <strong>{ROLES[invite.role].name}</strong>, with the address {invite.email}. The invitation is open until {formatDate(invite.expires_at)}.</p>
          <p className="muted">{ROLES[invite.role].line}</p>
          {twoStep
            ? <button type="button" className="primary" disabled={busy} onClick={() => accept(invite.id)}>{busy ? 'Accepting' : 'Accept'}</button>
            : <><p>First, sign in with two steps. If you don’t have it yet, you set it up on the next page.</p>
              <button type="button" className="primary" onClick={() => router.push(`/mfa?next=${encodeURIComponent(HERE)}`)}>Continue</button></>}
        </>
      )}
      {error && <p className="error" role="alert">{error} <button type="button" className="link" onClick={load}>Try again</button></p>}
      <p><button type="button" className="link" onClick={signOut}>Sign out</button></p>
    </div>
  );
}
