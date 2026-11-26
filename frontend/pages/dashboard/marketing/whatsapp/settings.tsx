import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import MarketingNav from '@/components/MarketingNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { WhatsAppTabs } from '@/components/WhatsAppParts';
import { currentTenantId, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import type { Overview } from './index';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function WhatsAppSettings() {
  return <AppShell><SettingsApp /></AppShell>;
}

function SettingsApp() {
  const account = useAccount();
  const admin = account?.isManager === true;
  const [data, setData] = useState<Overview['connection'] | null>(null);
  const [tenant, setTenant] = useState('');
  const [form, setForm] = useState({ mode: 'test', provider: 'meta', vendor_uid: '', phone_number_id: '', waba_id: '', display_phone: '', country_code: '', currency: 'USD', marketing_rate: '', utility_rate: '' });
  const [token, setToken] = useState('');
  const [secret, setSecret] = useState('');
  const [error, setError] = useState('');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const [o, t] = await Promise.all([rpc<Overview>('marketing', 'wa_overview'), currentTenantId()]);
      const c = o.connection;
      setData(c); setTenant(t);
      setForm({ mode: c.mode, provider: c.provider || 'meta', vendor_uid: c.vendor_uid || '', phone_number_id: c.phone_number_id || '', waba_id: c.waba_id || '', display_phone: c.display_phone || '', country_code: c.country_code || '',
        currency: c.currency || 'USD', marketing_rate: c.marketing_rate == null ? '' : String(c.marketing_rate), utility_rate: c.utility_rate == null ? '' : String(c.utility_rate) });
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('marketing', 'wa_save_connection', { p_data: form, p_token: token || null, p_app_secret: secret || null });
        setToken(''); setSecret(''); setProblem('');
        toast.success('Saved', { detail: form.mode === 'live' ? 'Campaigns now send real WhatsApp messages.' : 'Test mode: sending is simulated.' });
        load();
      } catch (err: any) { setProblem(err.message); }
    });
  };

  const forget = (which: 'token' | 'secret') => run(async () => {
    if (!(await confirmDialog(which === 'token' ? 'Remove the saved access token?' : 'Remove the saved app secret? Webhooks will be refused until you add it again.'))) return;
    try {
      await rpc('marketing', 'wa_save_connection', { p_data: { ...form, mode: 'test' }, p_token: which === 'token' ? '' : null, p_app_secret: which === 'secret' ? '' : null });
      toast.success('Removed, and switched to test mode'); load();
    } catch (err: any) { toast.error('Couldn’t remove it', { detail: err.message }); }
  });

  const head = <PageHead title="WhatsApp connection" line="Your WhatsApp Business number, through Meta or Waboom, and what each message costs you." />;
  if (error) return <div className="stack"><MarketingNav /><WhatsAppTabs />{head}<ErrorNotice title="Settings didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" aria-busy="true"><MarketingNav /><WhatsAppTabs />{head}<SkeletonTable rows={4} columns={2} /></div>;
  // What still stops real sending, in the order to fix it.
  const waboom = form.provider === 'waboom';
  const savedWaboom = data.provider === 'waboom';
  const missing = [
    savedWaboom && !data.vendor_uid ? 'Add your Waboom vendor ID' : '',
    !savedWaboom && !data.phone_number_id ? 'Add the Phone Number ID from Meta' : '',
    !data.has_token ? (savedWaboom ? 'Save your Waboom API token' : 'Save an access token') : '',
    !savedWaboom && !data.has_app_secret ? 'Save the app secret so delivery and STOP replies are trusted' : '',
    data.marketing_rate == null ? 'Add your per-message rates to see costs before sending' : '',
    data.mode !== 'live' ? 'Switch Sending to Live when the above is done' : ''
  ].filter(Boolean);

  const origin = typeof window !== 'undefined' ? window.location.origin : 'https://api.get-ly.com';
  const callback = `${origin}/api/whatsapp/webhook/${tenant}`;
  const set = (k: keyof typeof form) => (e: { target: { value: string } }) => setForm({ ...form, [k]: e.target.value });

  return (
    <div className="stack">
      <MarketingNav />
      <WhatsAppTabs />
      {head}
      <section className="card" aria-labelledby="ws-next">
        <h2 id="ws-next" className={m.title}>{missing.length ? 'Needs your attention' : 'Connected and sending for real'}</h2>
        {missing.length ? <ol className={m.attention}>{missing.map((x) => <li key={x}><span><span className="badge warn">To do</span> {x}</span></li>)}</ol>
          : <p className="small muted" style={{ margin: 0 }}>Everything is in place. Send yourself a test campaign first.</p>}
      </section>
      <div className={m.grid}>
        <section className="card">
          <h2 className={m.title}>Connection</h2>
          <form onSubmit={save}>
            <fieldset className={m.fields} disabled={!admin || busy}>
              <label>Sending
                <select value={form.mode} onChange={set('mode')}>
                  <option value="test">Test mode: simulate, nobody gets a message</option>
                  <option value="live">Live: send real WhatsApp messages</option>
                </select>
              </label>
              <label>Send through
                <select value={form.provider} onChange={set('provider')}>
                  <option value="meta">Meta WhatsApp Cloud API (your own Meta app)</option>
                  <option value="waboom">Waboom (dashboard.waboom.net)</option>
                </select>
              </label>
              {waboom && <label>Waboom vendor ID<input value={form.vendor_uid} autoComplete="off" placeholder="From Waboom: API & Webhook settings" onChange={set('vendor_uid')} />
                <span className={m.hint}>The ID in your Waboom API address: dashboard.waboom.net/api/<b>vendor-id</b>/…</span></label>}
              <label>{waboom ? 'Sending phone number ID (optional)' : 'Phone Number ID'}<input value={form.phone_number_id} inputMode="numeric" placeholder={waboom ? 'Leave empty to use Waboom’s default number' : 'From Meta’s WhatsApp API setup page'} onChange={set('phone_number_id')} /></label>
              {!waboom && <label>WhatsApp Business Account ID<input value={form.waba_id} inputMode="numeric" onChange={set('waba_id')} /></label>}
              <label>Number shown to customers<input value={form.display_phone} maxLength={40} placeholder="+44 7700 900123" onChange={set('display_phone')} /></label>
              <label>{waboom ? 'Waboom API token' : 'Access token'}
                <input type="password" autoComplete="off" value={token} placeholder={data.has_token ? 'Saved. Type a new one to replace it.' : waboom ? 'From Waboom: API & Webhook settings' : 'A permanent system user token'} onChange={(e) => setToken(e.target.value)} />
                {data.has_token && admin && <button type="button" className="small" onClick={() => forget('token')}>Remove saved token</button>}
              </label>
              {!waboom && <label>App secret
                <input type="password" autoComplete="off" value={secret} placeholder={data.has_app_secret ? 'Saved. Type a new one to replace it.' : 'From the Meta app’s basic settings'} onChange={(e) => setSecret(e.target.value)} />
                <span className={m.hint}>Used to check that webhook calls really come from Meta. Kept in an encrypted vault and never shown again.</span>
                {data.has_app_secret && admin && <button type="button" className="small" onClick={() => forget('secret')}>Remove saved secret</button>}
              </label>}
              <label>Country calling code<input value={form.country_code} inputMode="numeric" maxLength={4} placeholder="44" onChange={set('country_code')} />
                <span className={m.hint}>For numbers written the local way, like 07700 900123.</span></label>
              <div className={m.row}>
                <label className={m.grow}>Marketing rate per message<input value={form.marketing_rate} inputMode="decimal" placeholder="0.0500" onChange={set('marketing_rate')} /></label>
                <label className={m.grow}>Utility rate per message<input value={form.utility_rate} inputMode="decimal" placeholder="0.0100" onChange={set('utility_rate')} /></label>
                <label style={{ flex: '0 1 90px' }}>Currency<input value={form.currency} maxLength={3} onChange={(e) => setForm({ ...form, currency: e.target.value.toUpperCase() })} /></label>
              </div>
              <span className={m.hint}>Copy them from Meta’s pricing for the country you send to. Used for the cost estimate before each campaign.</span>
            </fieldset>
            {problem && <div role="alert"><ErrorNotice message={problem} /></div>}
            {admin ? <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save'}</button></div> : <p className="muted small">Only an owner or admin can change the connection.</p>}
          </form>
        </section>

        {waboom ? <section className="card">
          <h2 className={m.title}>Sending through Waboom</h2>
          <ol className="small" style={{ paddingLeft: 18, display: 'grid', gap: 8 }}>
            <li>Sign in at dashboard.waboom.net and open the API settings.</li>
            <li>Copy the vendor ID and an API access token into the fields on the left.</li>
            <li>Make sure each template you use here is approved in Waboom with the same name and language.</li>
            <li>Template words like {'{{1}}'} are sent as field_1, field_2 and so on.</li>
            <li>For delivery, read and STOP replies, paste this into Waboom’s webhook URL:{' '}
              {data.verify_token && savedWaboom
                ? <code style={{ wordBreak: 'break-all' }}>{`${origin}/api/whatsapp/waboom/${tenant}?key=${data.verify_token}`}</code>
                : <span className="muted">save this page with Waboom chosen to create it{admin ? '' : ' (owner or admin)'}</span>}</li>
          </ol>
          <p className="muted small">Keep the webhook address private: the key in it is what proves a call comes from your Waboom account. Send yourself a test campaign first.</p>
        </section> : <section className="card">
          <h2 className={m.title}>Webhook for delivery, read and STOP replies</h2>
          <ol className="small" style={{ paddingLeft: 18, display: 'grid', gap: 8 }}>
            <li>In your Meta app, open WhatsApp, then Configuration.</li>
            <li>Callback URL: <code style={{ wordBreak: 'break-all' }}>{callback}</code></li>
            <li>Verify token: {data.verify_token ? <code>{data.verify_token}</code> : <span className="muted">save this page once to create it{admin ? '' : ' (owner or admin)'}</span>}</li>
            <li>Subscribe to the <code>messages</code> field.</li>
            <li>Save the app secret on the left first. Calls without a valid signature are refused.</li>
          </ol>
          <p className="muted small">Meta may hold back some webhooks until your app is in Live mode. Real sending through Meta hasn’t been tried end to end on Get-ly yet, so send yourself a test campaign first.</p>
        </section>}
      </div>
    </div>
  );
}
