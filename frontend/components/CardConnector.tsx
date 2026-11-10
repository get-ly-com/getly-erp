import { FormEvent, useEffect, useMemo, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/core.module.css';

// Card and wallet payments at the till. Suggests the partners that work in the company's countries;
// Stripe and Razorpay are built in, the Test simulator needs nothing, and "Your own API" connects
// any local aggregator or bank by URL. Keys go to Vault and are never shown again.

type Partner = { code: string; name: string; countries: string[]; methods: string[]; adapter: 'stripe' | 'razorpay' | 'custom'; website: string; note: string | null };
type Data = {
  connector: { provider: string; partner: string | null; mode: 'test' | 'live'; is_active: boolean; config: Record<string, string>; has_secret: boolean } | null;
  countries: string[];
  partners: Partner[];
};

const METHOD: Record<string, string> = { card_present: 'card reader', pay_link: 'pay link', qr: 'QR', wallet: 'wallet', mobile_money: 'mobile money' };

export default function CardConnector({ canManage }: { canManage: boolean }) {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState({ provider: 'test', partner: '', mode: 'test' as 'test' | 'live', key_id: '', create_url: '', status_url: '', auth_header: 'Authorization', secret: '' });
  const { busy, run } = useSubmit();

  const load = () => rpc<Data>('commerce', 'card_connector').then((d) => {
    setData(d);
    const c = d.connector;
    if (c) setForm({ provider: c.provider, partner: c.partner || '', mode: c.mode, key_id: c.config.key_id || '', create_url: c.config.create_url || '', status_url: c.config.status_url || '', auth_header: c.config.auth_header || 'Authorization', secret: '' });
  }).catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  const local = useMemo(() => {
    if (!data) return [];
    const mine = new Set(data.countries);
    return data.partners.filter((p) => p.countries.some((c) => mine.has(c)));
  }, [data]);

  const choose = (p: Partner) => setForm((f) => ({ ...f, provider: p.adapter, partner: p.adapter === 'custom' ? p.code : '', secret: '' }));

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const config = form.provider === 'razorpay' ? { key_id: form.key_id.trim() }
          : form.provider === 'custom' ? { create_url: form.create_url.trim(), status_url: form.status_url.trim(), auth_header: form.auth_header.trim() || 'Authorization' } : {};
        await rpc('commerce', 'save_card_connector', {
          p_provider: form.provider, p_mode: form.provider === 'test' ? 'test' : form.mode, p_config: config,
          p_secret: form.secret ? form.secret : null, p_partner: form.provider === 'custom' && form.partner ? form.partner : null, p_active: true
        });
        toast.success('Card payments saved', { detail: form.provider === 'test' ? 'The till now runs card payments through the test simulator.' : `The till now takes card payments in ${form.mode} mode.` });
        setForm((f) => ({ ...f, secret: '' }));
        load();
      } catch (err: any) { toast.error('Couldn’t save card payments', { detail: err.message }); }
    });
  };

  const remove = () => run(async () => {
    if (!window.confirm('Turn off card payments at the till? The saved key is deleted.')) return;
    try { await rpc('commerce', 'remove_card_connector'); toast.success('Card payments turned off'); setData(null); load(); }
    catch (err: any) { toast.error('Couldn’t turn it off', { detail: err.message }); }
  });

  if (error) return <section className="card"><p className="error">{error}</p></section>;
  if (!data) return <section className="card"><p className="muted">Loading card payments…</p></section>;
  const c = data.connector;
  const partnerName = (code: string) => data.partners.find((p) => p.code === code)?.name || code;
  const needsSecret = form.provider !== 'test';

  return (
    <section className="card stack" aria-labelledby="card-payments-title">
      <div className={styles.head}>
        <div>
          <h3 id="card-payments-title">Card payments at the till</h3>
          <p className="muted small">
            {c ? <>On: <strong>{c.provider === 'custom' ? `${partnerName(c.partner || 'custom')} (your own API)` : c.provider === 'test' ? 'Test simulator' : partnerName(c.provider)}</strong> in {c.mode} mode{c.has_secret ? ', key saved' : ''}.</>
              : 'Off. Card payments are recorded by hand after the customer pays on your own terminal.'}
          </p>
        </div>
        {c && canManage && <button type="button" className="small ghost" disabled={busy} onClick={remove}>Turn off</button>}
      </div>

      <div>
        <strong className="small">Partners in your countries{data.countries.length ? ` (${data.countries.join(', ')})` : ''}</strong>
        {data.countries.length === 0 && <p className="muted small">Add your countries on the Countries page to see local partners.</p>}
        {local.length > 0 && (
          <ul className={styles.partners}>
            {local.map((p) => (
              <li key={p.code}>
                <div>
                  <a href={p.website} target="_blank" rel="noopener noreferrer"><strong>{p.name}</strong></a>
                  <span className="muted small">{p.methods.map((m) => METHOD[m] || m).join(', ')}{p.adapter !== 'custom' ? ' · built in' : ' · connect with your own API'}</span>
                </div>
                {canManage && <button type="button" className="small" onClick={() => choose(p)}>Use</button>}
              </li>
            ))}
          </ul>
        )}
        {data.countries.length > 0 && local.length === 0 && <p className="muted small">No partner on our list works in your countries yet. Use Your own API with any local aggregator or bank.</p>}
      </div>

      {canManage && (
        <form className="stack" onSubmit={save}>
          <div className="form-grid">
            <label>Provider
              <select id="card-provider" value={form.provider} onChange={(e) => setForm({ ...form, provider: e.target.value, secret: '' })}>
                <option value="test">Test simulator (no account needed)</option>
                <option value="stripe">Stripe</option>
                <option value="razorpay">Razorpay</option>
                <option value="custom">Your own API (any aggregator or bank)</option>
              </select>
            </label>
            {form.provider !== 'test' && (
              <label>Mode
                <select id="card-mode" value={form.mode} onChange={(e) => setForm({ ...form, mode: e.target.value as 'test' | 'live' })}>
                  <option value="test">Test (sandbox, no real money)</option>
                  <option value="live">Live</option>
                </select>
              </label>
            )}
            {form.provider === 'custom' && (
              <label>Partner
                <select id="card-partner" value={form.partner} onChange={(e) => setForm({ ...form, partner: e.target.value })}>
                  <option value="">Other / my own</option>
                  {data.partners.filter((p) => p.adapter === 'custom').map((p) => <option key={p.code} value={p.code}>{p.name}</option>)}
                </select>
              </label>
            )}
            {form.provider === 'razorpay' && <label>Key id<input id="card-key-id" placeholder={`rzp_${form.mode}_…`} value={form.key_id} onChange={(e) => setForm({ ...form, key_id: e.target.value })} /></label>}
            {form.provider === 'custom' && (
              <>
                <label style={{ gridColumn: '1 / -1' }}>Create payment URL<input id="card-create-url" placeholder="https://api.yourprovider.com/payments" value={form.create_url} onChange={(e) => setForm({ ...form, create_url: e.target.value })} /></label>
                <label style={{ gridColumn: '1 / -1' }}>Status URL (with {'{id}'})<input id="card-status-url" placeholder="https://api.yourprovider.com/payments/{id}" value={form.status_url} onChange={(e) => setForm({ ...form, status_url: e.target.value })} /></label>
                <label>Auth header name<input id="card-auth-header" value={form.auth_header} onChange={(e) => setForm({ ...form, auth_header: e.target.value })} /></label>
              </>
            )}
            {needsSecret && (
              <label>{form.provider === 'custom' ? 'Auth header value' : 'Secret key'}
                <input id="card-secret" type="password" autoComplete="off" placeholder={c?.has_secret && c.provider === form.provider ? 'Saved. Type a new one to replace it' : form.provider === 'stripe' ? `sk_${form.mode}_…` : ''}
                  value={form.secret} onChange={(e) => setForm({ ...form, secret: e.target.value })} />
              </label>
            )}
          </div>
          {form.provider === 'custom' && (
            <details className={styles.aiDraft}>
              <summary className="small"><strong>What your API needs to do</strong></summary>
              <p className="small">We send <code>POST</code> to the create URL with your header and this JSON:</p>
              <pre className="small">{'{ "amount": 12.50, "amount_minor": 1250, "currency": "KES", "reference": "s1abc…", "description": "Shop sale …", "mode": "test" }'}</pre>
              <p className="small">Answer with <code>{'{ "id": "…", "status": "pending" | "approved" | "declined", "pay_url": "https://…" }'}</code>. <code>pay_url</code> is optional: when given, the till shows it as a QR code for the customer. We then call the status URL every few seconds until the status is approved, declined or cancelled.</p>
            </details>
          )}
          <p className="muted small">Keys are stored encrypted and are only used by our server to take payments. Start in test mode and take a test sale before going live.</p>
          <div><button className="primary" disabled={busy}>Save card payments</button></div>
        </form>
      )}
      {!canManage && <p className="muted small">Only owners and admins can change card payments.</p>}
    </section>
  );
}
