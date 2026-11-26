import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import IntegrationsNav, { CodeBlock, IntegrationsLoading, dateTime } from '@/components/IntegrationsNav';
import ConnectedAccounts from '@/components/ConnectedAccounts';
import ShopifyStockSync from '@/components/ShopifyStockSync';
import Drawer from '@/components/Drawer';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { KIND_LABEL, PROVIDERS, Provider } from '@/lib/connectors';
import { rpc } from '@/lib/db';
import { intelligence } from '@/lib/intelligence';
import useSubmit from '@/lib/useSubmit';
import p from '@/styles/planning.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Ready-made connectors. Each one says plainly whether it is connected. QuickBooks, Xero and
// Shopify use the company's own app from the provider's developer site; Stripe uses a read-only
// restricted key. Card payments and calendars already have their own setup and are shown as they are.

export default function ConnectorsPage() {
  return <AppShell><Connectors /></AppShell>;
}

type Connection = {
  id: string; provider: Provider; status: 'needs_setup' | 'ready' | 'connected' | 'error'; client_id: string | null; has_secret: boolean;
  shop_domain: string | null; external_id: string | null; account_name: string | null; connected_at: string | null;
  last_sync_at: string | null; last_error: string | null; last_result: any; inbox: number;
};
type Data = {
  role: string; is_demo: boolean; connections: Connection[]; card_payments: boolean; calendar_feeds: number; calendar_errors: number;
  imports: { id: string; source: string; kind: string; file_name: string | null; status: string; rows_total: number; created: number; skipped: number; failed: number; created_by_email: string | null; created_at: string }[];
};

const STATUS: Record<string, [string, string]> = {
  needs_setup: ['Needs setup', 'draft'], ready: ['Ready to connect', 'pending'], connected: ['Connected', 'active'], error: ['Needs attention', 'failed']
};

function Connectors() {
  const account = useAccount();
  const manager = account?.role === 'owner' || account?.role === 'admin';
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [setup, setSetup] = useState<Provider | null>(null);
  const [openImport, setOpenImport] = useState<Data['imports'][number] | null>(null);
  const busy = useSubmit();
  const origin = typeof window === 'undefined' ? 'https://api.get-ly.com' : window.location.origin;

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('planning', 'connectors')); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  const connect = (provider: Provider) => busy.run(async () => {
    try {
      const { url } = await intelligence<{ url: string }>('oauth/start', { provider });
      window.location.assign(url);
    } catch (err: any) { toast.error('Couldn’t start connecting', { detail: err.message }); }
  });

  const disconnect = (provider: Provider) => busy.run(async () => {
    if (!(await confirmDialog(`Disconnect ${PROVIDERS[provider].name}? The app details and sign-in are deleted. Records you already imported stay.`))) return;
    try { await rpc('planning', 'disconnect', { p_provider: provider }); toast.success('Disconnected'); load(); }
    catch (err: any) { toast.error('Not disconnected', { detail: err.message }); }
  });

  if (!data) return <div className="stack"><IntegrationsNav />{error ? <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} /> : <IntegrationsLoading />}</div>;

  const connectedCount = data.connections.filter((c) => c.status === 'connected').length + (data.card_payments ? 1 : 0) + (data.calendar_feeds ? 1 : 0);

  return (
    <div className="stack">
      <IntegrationsNav />
      <div className="page-head">
        <div>
          <h1>Connectors</h1>
          <p className="muted">Bring your records in from the apps you use now. {connectedCount ? `${connectedCount} connected.` : 'Nothing is connected yet.'}</p>
        </div>
        <Link href="/dashboard/integrations/import" className="button primary">Import a file</Link>
      </div>
      {data.connections.some((c) => c.status === 'error') && (
        <p className="notice" role="status">
          <strong>Needs attention:</strong> {data.connections.filter((c) => c.status === 'error').map((c) => PROVIDERS[c.provider]?.name || c.provider).join(', ')} stopped syncing. Open {data.connections.filter((c) => c.status === 'error').length === 1 ? 'it' : 'each one'} below to see the problem and reconnect.
        </p>
      )}

      {data.is_demo && <p className="notice" style={{ margin: 0 }}>The demo doesn’t connect to outside apps, so these show how setup works. The import wizard works with your own files.</p>}

      <div className={p.connectors}>
        <ConnectedAccounts manager={manager} demo={data.is_demo} />
        {(Object.keys(PROVIDERS) as Provider[]).map((key) => {
          const info = PROVIDERS[key];
          const c = data.connections.find((x) => x.provider === key);
          const [label, pill] = STATUS[c?.status || 'needs_setup'];
          return (
            <section key={key} className={`card ${p.connector}`}>
              <div className={p.connectorHead}>
                <div style={{ display: 'flex', gap: 10, alignItems: 'center' }}>
                  <span className={p.logo} aria-hidden="true">{info.badge}</span>
                  <div><h3>{info.name}</h3><span className={`badge ${pill}`}>{label}</span></div>
                </div>
              </div>
              <p className="muted small" style={{ margin: 0 }}>{info.line}</p>
              {c?.status === 'connected' && (
                <dl className={p.kv}>
                  {c.account_name && <div><dt>Account</dt><dd>{c.account_name}</dd></div>}
                  <div><dt>Connected</dt><dd>{dateTime(c.connected_at)}</dd></div>
                  <div><dt>Last sync</dt><dd>{c.last_sync_at ? dateTime(c.last_sync_at) : 'Not yet'}</dd></div>
                </dl>
              )}
              {c?.last_error && <p className="error small" style={{ margin: 0 }}>{c.last_error}</p>}
              {!c || c.status === 'needs_setup' ? <p className="small" style={{ margin: 0 }}>Needs {info.needs}.</p> : null}
              {c?.status === 'connected' && (
                <div className="row-actions" style={{ flexWrap: 'wrap' }}>
                  {info.kinds.map((k) => (
                    <Link key={k} className="button small" href={`/dashboard/integrations/import?provider=${key}&kind=${k}`}>{KIND_LABEL[k].split(' (')[0]}</Link>
                  ))}
                </div>
              )}
              {key === 'shopify' && c?.status === 'connected' && manager && <ShopifyStockSync />}
              {key === 'shopify' && c?.status === 'connected' && c.inbox > 0 && (
                <p className="notice small" style={{ margin: 0 }}>
                  {c.inbox} new from Shopify since the last import.{' '}
                  <Link href="/dashboard/integrations/import?provider=shopify&kind=invoices&inbox=1">Orders</Link> ·{' '}
                  <Link href="/dashboard/integrations/import?provider=shopify&kind=items&inbox=1">Products</Link>
                </p>
              )}
              {manager && (
                <div className="row-actions">
                  {c?.status === 'ready' && key !== 'stripe' && <button className="small primary" disabled={busy.busy || data.is_demo} onClick={() => connect(key)}>Connect</button>}
                  <button className="small" onClick={() => setSetup(key)}>{c && c.status !== 'needs_setup' ? 'App details' : 'Set up'}</button>
                  {c && c.status !== 'needs_setup' && <button className="small ghost" disabled={busy.busy} onClick={() => disconnect(key)}>Disconnect</button>}
                </div>
              )}
            </section>
          );
        })}

        <section className={`card ${p.connector}`}>
          <div className={p.connectorHead}>
            <div style={{ display: 'flex', gap: 10, alignItems: 'center' }}>
              <span className={p.logo} aria-hidden="true">$</span>
              <div><h3>Card payments (Stripe Checkout)</h3><span className={`badge ${data.card_payments ? 'active' : 'draft'}`}>{data.card_payments ? 'Connected' : 'Not set up'}</span></div>
            </div>
          </div>
          <p className="muted small" style={{ margin: 0 }}>Pay-now links on invoices. Set up from any invoice’s pay-now link, where you choose the account card payments land in.</p>
          <div className="row-actions"><Link className="button small" href="/dashboard/accounting">Invoices</Link></div>
        </section>

        <section className={`card ${p.connector}`}>
          <div className={p.connectorHead}>
            <div style={{ display: 'flex', gap: 10, alignItems: 'center' }}>
              <span className={p.logo} aria-hidden="true">G</span>
              <div><h3>Google Calendar</h3><span className={`badge ${data.calendar_feeds ? (data.calendar_errors ? 'failed' : 'active') : 'draft'}`}>{data.calendar_feeds ? `${data.calendar_feeds} ${data.calendar_feeds === 1 ? 'calendar' : 'calendars'} connected` : 'Not set up'}</span></div>
            </div>
          </div>
          <p className="muted small" style={{ margin: 0 }}>
            The scheduler blocks busy times from each person’s own Google, Outlook or Apple calendar using its private iCal address. It reads busy times only, not event details. Each person adds theirs in Scheduler.
            {data.calendar_errors > 0 && ` ${data.calendar_errors} couldn’t be read last time.`}
          </p>
          <div className="row-actions"><Link className="button small" href="/dashboard/scheduler/settings">Scheduler settings</Link></div>
        </section>
      </div>

      <p className="sr-only" role="status" aria-live="polite">{data.connections.filter((x) => x.status === 'connected').length} apps connected, {data.imports.length} imports in history</p>
      <section className="card">
        <h3 className={p.cardTitle}>Import history <span>{data.imports.length ? `Last ${data.imports.length}` : ''}</span></h3>
        {data.imports.length === 0 ? <p className="muted" style={{ margin: 0 }}>Nothing imported yet. <Link href="/dashboard/integrations/import">Import a file</Link> or connect an app above.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>When</th><th>From</th><th>What</th><th className="num">Made</th><th className="num">Skipped</th><th className="num">Problems</th><th>By</th></tr></thead>
              <tbody>
                {data.imports.map((i) => (
                  <tr key={i.id} tabIndex={0} style={{ cursor: 'pointer' }} aria-label={`Open import from ${dateTime(i.created_at)}`}
                    onClick={() => setOpenImport(i)} onKeyDown={(e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); setOpenImport(i); } }}>
                    <td>{dateTime(i.created_at)}</td>
                    <td>{PROVIDERS[i.source as Provider]?.name || (i.source === 'excel' ? 'Excel file' : 'CSV file')}{i.file_name ? <span className="muted small"> · {i.file_name}</span> : ''}</td>
                    <td>{(KIND_LABEL as any)[i.kind] || (i.kind === 'history' ? 'Past monthly totals' : i.kind)}</td>
                    <td className="num">{i.created}</td>
                    <td className="num">{i.skipped}</td>
                    <td className="num">{i.failed ? <span className="badge failed">{i.failed}</span> : 0}</td>
                    <td className="muted small">{i.created_by_email || ''}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      <Drawer open={!!openImport} title={openImport ? ((KIND_LABEL as any)[openImport.kind] || openImport.kind) : ''} subtitle={openImport ? dateTime(openImport.created_at) : ''} onClose={() => setOpenImport(null)}
        footer={<Link className="button primary" href="/dashboard/integrations/import">Import another file</Link>}>
        {openImport && (
          <dl className={p.kv}>
            <div><dt>From</dt><dd>{PROVIDERS[openImport.source as Provider]?.name || (openImport.source === 'excel' ? 'Excel file' : 'CSV file')}</dd></div>
            {openImport.file_name && <div><dt>File</dt><dd>{openImport.file_name}</dd></div>}
            <div><dt>Status</dt><dd>{openImport.status}</dd></div>
            <div><dt>Rows</dt><dd>{openImport.rows_total}</dd></div>
            <div><dt>Made</dt><dd>{openImport.created}</dd></div>
            <div><dt>Skipped</dt><dd>{openImport.skipped}</dd></div>
            <div><dt>Problems</dt><dd>{openImport.failed}</dd></div>
            {openImport.created_by_email && <div><dt>By</dt><dd>{openImport.created_by_email}</dd></div>}
          </dl>
        )}
      </Drawer>
      {setup && <SetupModal provider={setup} connection={data.connections.find((c) => c.provider === setup) || null} origin={origin} onClose={() => setSetup(null)} onSaved={() => { setSetup(null); load(); }} />}
    </div>
  );
}

function SetupModal({ provider, connection, origin, onClose, onSaved }: { provider: Provider; connection: Connection | null; origin: string; onClose: () => void; onSaved: () => void }) {
  const info = PROVIDERS[provider];
  const [clientId, setClientId] = useState(connection?.client_id || '');
  const [secret, setSecret] = useState('');
  const [shop, setShop] = useState(connection?.shop_domain || '');
  const saving = useSubmit();
  const redirect = `${origin}/dashboard/integrations/callback`;

  const save = (event: FormEvent) => {
    event.preventDefault();
    saving.run(async () => {
      try {
        await rpc('planning', 'save_connector_app', { p_provider: provider, p_client_id: provider === 'stripe' ? null : clientId, p_client_secret: secret || null, p_shop: provider === 'shopify' ? shop : null });
        toast.success(provider === 'stripe' ? 'Stripe connected' : 'App details saved', { detail: provider === 'stripe' ? 'Bring in payouts as bank lines.' : 'Now press Connect to sign in.' });
        onSaved();
      } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
    });
  };

  return (
    <Modal title={`Set up ${info.name}`} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <p className="muted" style={{ margin: 0 }}>Get-ly connects through your own {provider === 'stripe' ? 'key' : 'app'}, so your data goes straight between {info.name} and your Get-ly company.</p>
        {provider === 'quickbooks' && (
          <ol className={p.steps}>
            <li>Sign in to <a href={info.console} target="_blank" rel="noreferrer">{info.consoleName}</a> and create an app with the Accounting scope.</li>
            <li>Under Keys and credentials, add this redirect URI: <CodeBlock value={redirect} label="Redirect URI copied" /></li>
            <li>Copy the client ID and client secret here. Development keys reach your sandbox company; production keys reach your real one.</li>
          </ol>
        )}
        {provider === 'xero' && (
          <ol className={p.steps}>
            <li>Sign in to <a href={info.console} target="_blank" rel="noreferrer">{info.consoleName}</a> and create a web app.</li>
            <li>Set the redirect URI to: <CodeBlock value={redirect} label="Redirect URI copied" /></li>
            <li>Copy the client ID and generate a client secret, then paste both here. Get-ly asks to read contacts, items and invoices only.</li>
          </ol>
        )}
        {provider === 'shopify' && (
          <ol className={p.steps}>
            <li>In <a href={info.console} target="_blank" rel="noreferrer">{info.consoleName}</a>, create an app for your store with read access to products, orders and customers, and read and write access to inventory with read access to locations (for stock sync).</li>
            <li>Set the allowed redirect URL to: <CodeBlock value={redirect} label="Redirect URL copied" /></li>
            <li>Paste the client ID and client secret here, with your shop address. When you connect, Get-ly adds webhooks so new orders and product changes arrive by themselves, and new customers come in as leads.</li>
          </ol>
        )}
        {provider === 'stripe' && (
          <ol className={p.steps}>
            <li>In the <a href={info.console} target="_blank" rel="noreferrer">{info.consoleName}</a>, create a restricted key.</li>
            <li>Give it read access to Payouts and Balance only. Leave everything else as none.</li>
            <li>Paste it here. It is kept encrypted and only owners and admins can use it.</li>
          </ol>
        )}
        {provider !== 'stripe' && <label>Client ID<input required value={clientId} onChange={(e) => setClientId(e.target.value)} autoComplete="off" /></label>}
        <label>{provider === 'stripe' ? 'Restricted key' : 'Client secret'}{connection?.has_secret && provider !== 'stripe' && <span className="muted small"> (saved; leave empty to keep it)</span>}
          <input type="password" required={!connection?.has_secret || provider === 'stripe'} value={secret} onChange={(e) => setSecret(e.target.value)} autoComplete="new-password" />
        </label>
        {provider === 'shopify' && <label>Shop address<input required value={shop} onChange={(e) => setShop(e.target.value)} placeholder="your-shop.myshopify.com" /></label>}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={saving.busy}>Save</button></div>
      </form>
    </Modal>
  );
}
