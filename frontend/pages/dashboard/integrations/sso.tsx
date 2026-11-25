import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import IntegrationsNav, { IntegrationsLoading, dateTime } from '@/components/IntegrationsNav';
import { toast } from '@/components/Toast';
import { appRoute, integrationsRpc } from '@/lib/companyRpc';
import useSubmit from '@/lib/useSubmit';

const ENABLED = process.env.NEXT_PUBLIC_ENABLE_SSO === 'true';

export default function SingleSignOn() {
  return <AppShell><SsoApp /></AppShell>;
}

type Form = {
  protocol: 'saml' | 'oidc'; domains: string; metadata_url: string; metadata_xml: string;
  oidc_issuer: string; oidc_client_id: string; default_role: 'member' | 'admin'; enforce_sso: boolean;
};

const blank: Form = { protocol: 'saml', domains: '', metadata_url: '', metadata_xml: '', oidc_issuer: '', oidc_client_id: '', default_role: 'member', enforce_sso: false };

function SsoApp() {
  const [saved, setSaved] = useState<any>(undefined);
  const [form, setForm] = useState<Form>(blank);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const fill = (row: any) => {
    setSaved(row);
    if (row) setForm({ ...blank, ...row, domains: (row.domains || []).join(', '), metadata_url: row.metadata_url || '', metadata_xml: '', oidc_issuer: row.oidc_issuer || '', oidc_client_id: row.oidc_client_id || '' });
  };

  const load = async () => {
    try { fill(await integrationsRpc('sso_get')); setError(''); } catch (err: any) { setError(err.message); setSaved(null); }
  };
  useEffect(() => { if (ENABLED) load(); }, []);

  const head = (
    <div className="page-head"><div>
      <h1>Single sign-on</h1>
      <p className="muted">Let your team sign in with your company identity provider (Okta, Microsoft Entra ID, Google Workspace and others that speak SAML 2.0).</p>
    </div></div>
  );

  if (!ENABLED) {
    return <div className="stack"><IntegrationsNav />{head}
      <div className="card"><p>Single sign-on isn’t switched on yet. Ask Get-ly to turn it on for your company.</p></div></div>;
  }
  if (saved === undefined) return <div className="stack"><IntegrationsNav />{error ? <ErrorNotice message={error} onRetry={load} /> : <IntegrationsLoading />}</div>;

  const set = <K extends keyof Form>(key: K, value: Form[K]) => setForm((f) => ({ ...f, [key]: value }));

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        fill(await integrationsRpc('sso_save', { p: {
          ...form, domains: form.domains.split(/[\s,]+/).filter(Boolean),
          metadata_xml: form.metadata_xml.trim() || null
        } }));
        setError('');
        toast.success('SSO settings saved');
      } catch (err: any) { setError(err.message); }
    });
  };

  const register = () => run(async () => {
    try {
      await appRoute('/api/enterprise/sso-register');
      await load();
      toast.success('Identity provider connected', { detail: 'People with these email domains can now use “Sign in with SSO”.' });
    } catch (err: any) { setError(err.message); await load(); }
  });

  const status = saved?.status === 'registered' ? 'Connected' : saved?.status === 'error' ? 'Couldn’t connect' : saved ? 'Saved, not connected yet' : 'Not set up';
  const origin = typeof window === 'undefined' ? '' : window.location.origin;
  const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL || 'https://<project>.supabase.co';

  return (
    <div className="stack">
      <IntegrationsNav />
      {head}
      {error && <ErrorNotice message={error} />}

      <div className="card">
        <h2>Status: {status}</h2>
        {saved?.last_error && <p className="muted">Last problem: {saved.last_error}</p>}
        {saved?.updated_at && <p className="muted small">Last changed {dateTime(saved.updated_at)}</p>}
        <h3>Details for your identity provider</h3>
        <div className="table-wrap"><table><caption className="sr-only">Details for your identity provider</caption><tbody>
          <tr><td>Entity ID / Audience</td><td><code>{supabaseUrl}/auth/v1/sso/saml/metadata</code></td></tr>
          <tr><td>ACS (reply) URL</td><td><code>{supabaseUrl}/auth/v1/sso/saml/acs</code></td></tr>
          <tr><td>Name ID</td><td>Email address</td></tr>
          <tr><td>Attributes</td><td><code>email</code> (needed), <code>name</code></td></tr>
          <tr><td>Sign-in page</td><td><code>{origin}/login</code> → “Sign in with SSO”</td></tr>
        </tbody></table></div>
      </div>

      <form className="card stack" onSubmit={save}>
        <h2>Settings</h2>
        <label>Protocol
          <select value={form.protocol} onChange={(e) => set('protocol', e.target.value as Form['protocol'])}>
            <option value="saml">SAML 2.0</option>
            <option value="oidc">OpenID Connect (saved only; connection coming later)</option>
          </select>
        </label>
        <label>Email domains (comma separated)
          <input value={form.domains} onChange={(e) => set('domains', e.target.value)} placeholder="acme.com, acme.co.uk" required />
        </label>
        {form.protocol === 'saml' ? (
          <>
            <label>Metadata URL
              <input type="url" value={form.metadata_url} onChange={(e) => set('metadata_url', e.target.value)} placeholder="https://idp.example.com/app/metadata" />
            </label>
            <label>…or paste the metadata XML {saved?.has_metadata_xml && <span className="muted small">(XML saved; paste again to replace)</span>}
              <textarea rows={5} value={form.metadata_xml} onChange={(e) => set('metadata_xml', e.target.value)} placeholder="<EntityDescriptor …>" />
            </label>
          </>
        ) : (
          <>
            <label>Issuer URL<input type="url" value={form.oidc_issuer} onChange={(e) => set('oidc_issuer', e.target.value)} placeholder="https://login.example.com" /></label>
            <label>Client ID<input value={form.oidc_client_id} onChange={(e) => set('oidc_client_id', e.target.value)} /></label>
          </>
        )}
        <label>Role for new people who sign in with SSO
          <select value={form.default_role} onChange={(e) => set('default_role', e.target.value as Form['default_role'])}>
            <option value="member">Member</option>
            <option value="admin">Admin</option>
          </select>
        </label>
        <label className="row">
          <input type="checkbox" checked={form.enforce_sso} onChange={(e) => set('enforce_sso', e.target.checked)} />
          Require SSO for these domains (the login page sends them to SSO instead of a password)
        </label>
        <div className="row">
          <button className="button primary" type="submit" disabled={busy}>Save settings</button>
          <button className="button" type="button" disabled={busy || !saved || form.protocol !== 'saml'} onClick={register}>
            {saved?.status === 'registered' ? 'Update connection' : 'Connect identity provider'}
          </button>
        </div>
      </form>
    </div>
  );
}
