import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { BrandLockup } from '@/components/BrandMark';
import ErrorNotice from '@/components/ErrorNotice';
import { getSupabase } from '@/lib/supabase';
import { answerUrl, returnsTo } from '@/lib/mcp/redirect';
import useSubmit from '@/lib/useSubmit';

// An AI tool (Claude, ChatGPT, Cursor...) sends the person here to connect it to ErpJoy (OAuth 2.1 with PKCE,
// migration 9070). Nothing is shared until they press Allow, and the database checks the return address again.

type Company = { id: string; name: string; role: string; blocked: string | null; can_switch_on: boolean; write_mode: 'off' | 'approve' | 'direct' };
type Info = { client: string; companies: Company[] };
type Scope = 'read' | 'write';

const one = (value: unknown) => (typeof value === 'string' ? value : '');

export default function Authorize() {
  const router = useRouter();
  const q = router.query;
  const redirect = one(q.redirect_uri);
  const client = one(q.client_id);
  const challenge = one(q.code_challenge);
  const [info, setInfo] = useState<Info | null>(null);
  const [email, setEmail] = useState('');
  const [companyId, setCompanyId] = useState('');
  const [scope, setScope] = useState<Scope>('read');
  const [error, setError] = useState('');
  const [leaving, setLeaving] = useState(false);
  const { busy, run } = useSubmit();

  const ask = async (name: string, args: Record<string, unknown>) => {
    const { data, error: problem } = await getSupabase().schema('public').rpc(name, args);
    if (problem) throw new Error(problem.message);
    return data as any;
  };
  const load = async () => {
    const found: Info = await ask('mcp_consent_info', { p_client: client, p_redirect: redirect });
    setInfo(found);
    setCompanyId((now) => now || (found.companies.find((c) => !c.blocked) || found.companies[0])?.id || '');
  };

  useEffect(() => {
    if (!router.isReady) return;
    (async () => {
      const resource = one(q.resource).replace(/\/$/, '');
      if (one(q.response_type) !== 'code' || one(q.code_challenge_method) !== 'S256' || !challenge || !client || !redirect
        || (resource && resource !== `${window.location.origin}/api/mcp`)) {
        throw new Error('This connection link is not valid. Start again from your AI tool.');
      }
      const auth = getSupabase().auth;
      const signIn = () => { router.replace(`/login?next=${encodeURIComponent(router.asPath)}`); };
      const { data } = await auth.getSession();
      if (!data.session) return signIn();
      // A saved sign-in that can't be read counts as signed out
      const level = await auth.mfa.getAuthenticatorAssuranceLevel().then((r) => r.data, () => null);
      if (!level) return signIn();
      if (level.nextLevel === 'aal2' && level.currentLevel !== 'aal2') { router.replace(`/mfa?next=${encodeURIComponent(router.asPath)}`); return; }
      setEmail(data.session.user.email || '');
      await load();
    })().catch((err) => setError(err?.message || 'Something went wrong. Please try again.'));
  }, [router.isReady]);

  const company = info?.companies.find((c) => c.id === companyId);
  const wantsWrite = !one(q.scope) || one(q.scope).split(' ').includes('write');
  const canWrite = wantsWrite && !!company && company.write_mode !== 'off' && company.role !== 'viewer';
  const switchedOff = !!company?.blocked && /switched off/.test(company.blocked);

  const guarded = (task: () => Promise<void>) => run(async () => {
    setError('');
    try { await task(); } catch (err: any) { setError(err?.message || 'That didn’t work. Please try again.'); }
  });
  const switchOn = () => guarded(async () => {
    await ask('mcp_settings_save', { p_tenant: companyId, p_data: { enabled: true } });
    await load();
  });
  const allow = () => guarded(async () => {
    const code = await ask('mcp_consent', { p_tenant: companyId, p_client: client, p_redirect: redirect, p_challenge: challenge, p_scope: canWrite ? scope : 'read' });
    setLeaving(true);
    window.location.assign(answerUrl(redirect, { code, state: one(q.state), iss: window.location.origin }));
  });
  const cancel = () => { setLeaving(true); window.location.assign(answerUrl(redirect, { error: 'access_denied', state: one(q.state), iss: window.location.origin })); };
  const otherAccount = async () => {
    await getSupabase().auth.signOut();
    router.replace(`/login?next=${encodeURIComponent(router.asPath)}`);
  };

  return (
    <div className="auth">
      <Head><title>Connect an AI tool | ErpJoy</title><meta name="robots" content="noindex" /></Head>
      <BrandLockup href="https://erpjoy.com" className="login-brand" size={34} />
      {!info && <h1>Connect an AI tool</h1>}
      {!info && !error && <p className="muted" role="status">Loading…</p>}
      {error && <ErrorNotice message={error} />}
      {error && /two-step/i.test(error) && <p><Link href={`/mfa?next=${encodeURIComponent(router.asPath)}`}>Set up two-step sign-in</Link></p>}

      {info && leaving && (
        <>
          <h1>Back to your AI tool</h1>
          <p className="muted" role="status">If nothing opens, go back to it yourself. You can close this page.</p>
        </>
      )}

      {info && !leaving && (
        <>
          <h1>Connect {info.client} to ErpJoy?</h1>
          <p>It will sign in as <strong>{email}</strong>, and the answer goes to <strong>{returnsTo(redirect)}</strong>. Only continue if you started this yourself just now.</p>
          {info.companies.length === 0 && <p className="notice">You&apos;re not in a company yet. <Link href="/start">Set one up</Link> first.</p>}
          {info.companies.length > 0 && (
            <form onSubmit={(event) => { event.preventDefault(); allow(); }}>
              <label>Company
                <select value={companyId} onChange={(event) => { setCompanyId(event.target.value); setScope('read'); }}>
                  {info.companies.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
                </select>
              </label>
              {company?.blocked && (
                <div className="notice">
                  <p style={{ margin: 0 }}>{company.blocked}.</p>
                  {switchedOff && company.can_switch_on && <button type="button" className="small" style={{ marginTop: 8 }} disabled={busy} onClick={switchOn}>Switch on AI connections</button>}
                  {switchedOff && !company.can_switch_on && <p style={{ margin: 0 }}>Ask an owner or admin to switch them on.</p>}
                </div>
              )}
              {!company?.blocked && (
                <fieldset style={{ border: 0, padding: 0, margin: 0, display: 'grid', gap: 10 }}>
                  <legend style={{ fontWeight: 600, marginBottom: 6 }}>What it can do</legend>
                  <label style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
                    <input type="radio" name="scope" checked={scope === 'read' || !canWrite} onChange={() => setScope('read')} style={{ width: 'auto', marginTop: 3 }} />
                    <span>Read only<br /><span className="muted small">See the records you can see: customers, invoices, projects, tickets and more.</span></span>
                  </label>
                  {canWrite && (
                    <label style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
                      <input type="radio" name="scope" checked={scope === 'write'} onChange={() => setScope('write')} style={{ width: 'auto', marginTop: 3 }} />
                      <span>Read and make changes<br /><span className="muted small">
                        {company?.write_mode === 'direct'
                          ? 'Changes are saved straight away, without asking you.'
                          : 'Each change waits until you approve it in ErpJoy.'} It can&apos;t delete or pay anything, or send invoices and quotes.
                      </span></span>
                    </label>
                  )}
                </fieldset>
              )}
              <p className="muted small" style={{ margin: 0 }}>What it reads is sent to the company that runs the tool. You can disconnect it at any time in Integrations, AI connections. It ends by itself after 90 days.</p>
              <button className="primary" disabled={busy || !company || !!company.blocked}>Allow</button>
              <button type="button" disabled={busy} onClick={cancel}>Cancel</button>
            </form>
          )}
          <p><button type="button" className="link" onClick={otherAccount}>Use a different account</button></p>
        </>
      )}
    </div>
  );
}
