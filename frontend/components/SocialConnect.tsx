import { FormEvent, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { PlatformMark } from '@/components/SocialForms';
import SocialKeyConnect from '@/components/SocialKeyConnect';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { socialApi } from '@/lib/socialApi';
import { Network, REDIRECT_PATH, SCOPES, VERIFIED } from '@/lib/socialNetworks';
import useSubmit from '@/lib/useSubmit';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton from '@/components/Skeleton';
import ss from '@/styles/social.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Bluesky, Mastodon, Telegram, Discord and Slack are in SocialKeyConnect.
// "Connect Facebook / Instagram / LinkedIn / X / TikTok / YouTube / Pinterest" on the social Accounts page. Each network needs a
// developer app (the company's own, or ErpJoy's shared one). The client ID is kept in the
// database and the secret in Vault; sign-ins for each account are kept in Vault too.

const NETWORKS: { id: Network; name: string; platforms: string[]; button: string }[] = [
  { id: 'meta', name: 'Facebook and Instagram', platforms: ['facebook', 'instagram'], button: 'Connect Facebook / Instagram' },
  { id: 'linkedin', name: 'LinkedIn', platforms: ['linkedin'], button: 'Connect LinkedIn' },
  { id: 'x', name: 'X', platforms: ['x'], button: 'Connect X' },
  { id: 'tiktok', name: 'TikTok', platforms: ['tiktok'], button: 'Connect TikTok' },
  { id: 'google', name: 'YouTube', platforms: ['youtube'], button: 'Connect YouTube' },
  { id: 'pinterest', name: 'Pinterest', platforms: ['pinterest'], button: 'Connect Pinterest' }
];

const SETUP: Record<Network, { where: string; href: string; steps: string[] }> = {
  meta: {
    where: 'Meta for Developers', href: 'https://developers.facebook.com/apps',
    steps: [
      'Create an app of type “Business” and add the “Facebook Login for Business” product.',
      'Under Facebook Login settings, add the redirect URL below to “Valid OAuth Redirect URIs”.',
      'Copy the App ID and App secret from App settings > Basic and paste them here.',
      'Before other people can connect, Meta has to approve the permissions in App Review. Until then only people with a role on the app can connect.',
      'Instagram must be a Business or Creator account linked to a Facebook Page you manage.'
    ]
  },
  linkedin: {
    where: 'LinkedIn Developer Portal', href: 'https://www.linkedin.com/developers/apps',
    steps: [
      'Create an app and link it to your company’s LinkedIn Page.',
      'Request the “Community Management API” product. LinkedIn reviews this; it can take a few days.',
      'Under Auth, add the redirect URL below to “Authorized redirect URLs for your app”.',
      'Copy the Client ID and Primary Client Secret and paste them here.',
      'You need to be an admin of the LinkedIn Page you connect.'
    ]
  },
  x: {
    where: 'X Developer Portal', href: 'https://developer.x.com/en/portal/dashboard',
    steps: [
      'Create a project and app, then open “User authentication settings”.',
      'Choose OAuth 2.0, app type “Web App” (confidential client), and “Read and write” permissions.',
      'Add the redirect URL below as the Callback URI.',
      'Copy the OAuth 2.0 Client ID and Client Secret and paste them here.',
      'Posting works on every plan. Bringing mentions into the inbox needs the Basic tier or higher.'
    ]
  },
  tiktok: {
    where: 'TikTok for Developers', href: 'https://developers.tiktok.com/apps',
    steps: [
      'Create an app and add the “Login Kit” and “Content Posting API” products, with Direct Post switched on.',
      'Add the redirect URL below under Login Kit.',
      'Verify the website your videos are stored on (URL properties), so TikTok can fetch them from a link.',
      'Copy the Client key and Client secret and paste them here.',
      'Until TikTok audits the app, posts can only be private. TikTok does not let apps read or answer comments.'
    ]
  },
  google: {
    where: 'Google Cloud Console', href: 'https://console.cloud.google.com/apis/credentials',
    steps: [
      'Create a project and turn on the “YouTube Data API v3”.',
      'Set up the OAuth consent screen, then create an OAuth client ID of type “Web application”.',
      'Add the redirect URL below to “Authorised redirect URIs”.',
      'Copy the Client ID and Client secret and paste them here.',
      'Videos are copied from the post’s link (a public video file, up to 50 MB). Until Google audits the app, uploads stay private.'
    ]
  },
  pinterest: {
    where: 'Pinterest Developers', href: 'https://developers.pinterest.com/apps/',
    steps: [
      'Create an app and ask for Standard access (trial access only creates pins you can see).',
      'Add the redirect URL below under “Redirect URIs”.',
      'Copy the App ID and App secret key and paste them here.',
      'Each board connects as its own account. Every pin needs an image. Pinterest does not let apps read or answer comments.'
    ]
  }
};

const STATUS: Record<string, { label: string; cls: string }> = {
  connected: { label: 'Connected', cls: 'active' },
  reconnect: { label: 'Reconnect needed', cls: 'due' },
  disconnected: { label: 'Not connected', cls: 'inactive' }
};

export default function SocialConnect({ onChange }: { onChange?: () => void }) {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [setup, setSetup] = useState<Network | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try { setData(await rpc('social', 'connect_status', {})); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const connect = (network: Network) => run(async () => {
    try {
      const { url } = await socialApi<{ url: string }>('oauth/start', { network });
      window.location.assign(url);
    } catch (err: any) {
      toast.error('Couldn’t start connecting', { detail: err.message });
    }
  });
  const disconnect = (c: any) => run(async () => {
    if (!(await confirmDialog(`Disconnect ${c.handle}? Scheduled posts for it will wait for you to post them by hand.`))) return;
    try {
      setData(await rpc('social', 'disconnect_account', { p_account: c.account_id }));
      toast.success('Disconnected');
      onChange?.();
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });
  const retry = (t: any) => run(async () => {
    try { await rpc('social', 'retry_publish', { p_target: t.target }); toast.success('We’ll try that post again in the next few minutes'); await load(); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  if (error) return <ErrorNotice title="Connected accounts didn’t load" message={error} onRetry={load} />;
  if (!data) return <div className="card" role="status" aria-label="Loading connected accounts"><Skeleton width="35%" height={18} /><Skeleton height={64} style={{ marginTop: 12 }} /></div>;
  const needsReconnect = (data.connections || []).filter((c: any) => c.status === 'reconnect');
  const failed = data.failed_posts || [];
  const app = (n: Network) => (data.networks || []).find((x: any) => x.network === n) || {};
  const conns = (n: Network) => (data.connections || []).filter((c: any) => c.network === n);

  // The accounts connected on one network
  const rows = (list: any[], reconnect: (c: any) => void, name: string) => (
    <div className="table-wrap">
      <table>
        <caption className="sr-only">{name} accounts connected</caption>
        <tbody>
          {list.map((c: any) => (
            <tr key={c.account_id}>
              <td><PlatformMark platform={c.platform} /> <strong>{c.handle}</strong></td>
              <td><span className={`badge ${STATUS[c.status]?.cls || ''}`}>{STATUS[c.status]?.label || c.status}</span>
                {c.last_error && <div className="muted small">{c.last_error}</div>}</td>
              <td className={`muted small ${ss.hideSm}`}>{c.last_sync_at && !['telegram', 'discord', 'slack'].includes(c.platform) ? `Comments checked ${new Date(c.last_sync_at).toLocaleString()}` : ['telegram', 'discord', 'slack'].includes(c.platform) ? '' : 'Comments not checked yet'}</td>
              <td>
                {data.can_manage && !data.demo && (
                  <div className={`row-actions ${ss.itemActions}`}>
                    {c.status !== 'connected' && <button className="small" disabled={busy} onClick={() => reconnect(c)} aria-label={`Reconnect ${c.handle}`}>Reconnect</button>}
                    {c.status !== 'disconnected' && <button className="small ghost danger" disabled={busy} onClick={() => disconnect(c)} aria-label={`Disconnect ${c.handle}`}>Disconnect</button>}
                  </div>
                )}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );

  return (
    <div className="card stack">
      <div>
        <h2 style={{ margin: 0 }}>Connected accounts</h2>
        <p className="muted" style={{ margin: '4px 0 0' }}>
          Connect an account and its scheduled posts go out on their own at their time, comments arrive in the inbox every 15 minutes, and you can reply from ErpJoy.
        </p>
      </div>
      {(needsReconnect.length > 0 || failed.length > 0) && (
        <div className={ss.attention} role="status">
          <h3 style={{ margin: '0 0 6px' }}>Needs attention</h3>
          <ul>
            {needsReconnect.length > 0 && <li><span className="badge due">Reconnect</span>{needsReconnect.length} {needsReconnect.length === 1 ? 'account needs' : 'accounts need'} signing in again before posts can go out: {needsReconnect.map((c: any) => c.handle).join(', ')}</li>}
            {failed.length > 0 && <li><span className="badge failed">Didn’t post</span>{failed.length} {failed.length === 1 ? 'post' : 'posts'} didn’t go out. Try again below.</li>}
          </ul>
        </div>
      )}
      {data.demo && <p className="notice" style={{ margin: 0 }}>The demo company never connects to real networks. Sign up for your own account to try this.</p>}
      {!data.demo && !data.server_ready && <p className="notice" style={{ margin: 0 }}>Automatic posting isn’t switched on for this server yet, so connected posts will wait.</p>}

      <h3 style={{ margin: 0 }}>Ready in a minute</h3>
      <SocialKeyConnect data={data} rows={rows} onConnected={() => { load(); onChange?.(); }} />

      <h3 style={{ margin: 0 }}>Needs a developer app first</h3>
      {NETWORKS.map((n) => {
        const a = app(n.id);
        const ready = Boolean(a.company_app?.has_secret || a.getly_app);
        const list = conns(n.id);
        return (
          <div key={n.id} style={{ borderTop: '1px solid var(--border)', paddingTop: 12, display: 'grid', gap: 8 }}>
            <div style={{ display: 'flex', gap: 10, alignItems: 'center', flexWrap: 'wrap' }}>
              {n.platforms.map((p) => <PlatformMark key={p} platform={p} />)}
              <strong>{n.name}</strong>
              <span className="badge pending" title={VERIFIED[n.id].note}>Not yet tested with a live account</span>
              <span style={{ flex: 1 }} />
              {data.can_manage && !data.demo && (
                <>
                  <button className="small" onClick={() => setSetup(n.id)} aria-label={`${a.company_app ? 'App settings' : 'Set up app'} for ${n.name}`}>{a.company_app ? 'App settings' : 'Set up app'}</button>
                  <button className="small" disabled={busy || !ready} aria-busy={busy || undefined} title={ready ? '' : 'Set up the app first'} onClick={() => connect(n.id)}>{n.button}</button>
                  {!ready && <span className="muted small">Set up the app first</span>}
                </>
              )}
            </div>
            <p className="muted small" style={{ margin: 0 }}>
              {a.company_app ? `Uses your own app (client ID ${a.company_app.client_id}).` : a.getly_app ? 'Uses ErpJoy’s shared app.' : 'No app set up yet.'}{' '}
              {VERIFIED[n.id].note}
            </p>
            {list.length > 0 && rows(list, () => connect(n.id), n.name)}
          </div>
        );
      })}

      {(data.failed_posts || []).length > 0 && (
        <div style={{ borderTop: '1px solid var(--border)', paddingTop: 12 }}>
          <strong>Posts that didn’t go out</strong>
          <ul style={{ margin: '8px 0 0', paddingLeft: 18 }}>
            {data.failed_posts.map((t: any) => (
              <li key={t.target} style={{ marginBottom: 6 }}>
                <PlatformMark platform={t.platform} /> <strong>{t.title}</strong> <span className="muted small">{t.error}</span>{' '}
                <button className="small" disabled={busy} onClick={() => retry(t)} aria-label={`Try posting ${t.title} again`}>Try again</button>
              </li>
            ))}
          </ul>
        </div>
      )}

      {setup && <AppSetup network={setup} current={app(setup).company_app} onClose={() => setSetup(null)} onSaved={(next) => { setData(next); setSetup(null); }} />}
    </div>
  );
}

function AppSetup({ network, current, onClose, onSaved }: { network: Network; current: any; onClose: () => void; onSaved: (data: any) => void }) {
  const [clientId, setClientId] = useState(current?.client_id || '');
  const [secret, setSecret] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const info = SETUP[network];
  const redirect = typeof window !== 'undefined' ? `${window.location.origin}${REDIRECT_PATH}` : `https://app.erpjoy.com${REDIRECT_PATH}`;
  const name = NETWORKS.find((n) => n.id === network)!.name;

  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        const next = await rpc('social', 'save_network_app', { p_network: network, p_client_id: clientId, p_client_secret: secret });
        toast.success('App saved');
        onSaved(next);
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => run(async () => {
    if (!(await confirmDialog('Remove this app? Accounts already connected keep working until their sign-in runs out.'))) return;
    try { onSaved(await rpc('social', 'remove_network_app', { p_network: network })); toast.success('App removed'); }
    catch (err: any) { setError(err.message); }
  });

  return (
    <Modal title={`${name} app`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted" style={{ marginTop: 0 }}>
          In <a href={info.href} target="_blank" rel="noopener noreferrer">{info.where}</a>:
        </p>
        <ol style={{ paddingLeft: 18, marginTop: 0 }}>{info.steps.map((s) => <li key={s} style={{ marginBottom: 4 }}>{s}</li>)}</ol>
        <label>Redirect URL to register
          <input readOnly value={redirect} onFocus={(e) => e.currentTarget.select()} />
        </label>
        <p className="muted small">Permissions ErpJoy asks for: {SCOPES[network].join(', ')}</p>
        <div className="form-grid">
          <label>{network === 'meta' || network === 'pinterest' ? 'App ID' : network === 'tiktok' ? 'Client key' : 'Client ID'}<input required maxLength={200} value={clientId} onChange={(e) => setClientId(e.target.value)} /></label>
          <label>{network === 'meta' || network === 'pinterest' ? 'App secret' : 'Client secret'}
            <input type="password" autoComplete="off" maxLength={500} required={!current?.has_secret} placeholder={current?.has_secret ? 'Saved. Paste a new one to replace it' : ''}
              value={secret} onChange={(e) => setSecret(e.target.value)} />
          </label>
        </div>
        <p className="muted small">The secret is stored encrypted in Supabase Vault and only our server reads it.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save app</button>
          {current && <button type="button" className="danger" disabled={busy} onClick={remove}>Remove app</button>}
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
