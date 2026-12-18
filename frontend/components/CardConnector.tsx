import { FormEvent, useEffect, useMemo, useState } from 'react';
import { EXTRA_SPEC, EXTRA_SPECS } from '@/lib/gatewaySpecs';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/core.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Card and wallet payments through the company's OWN gateway account, used by the till AND by every
// invoice "Pay now" link (migration 953). Suggests the partners that work in the company's countries;
// 17 gateways are built in, the Test simulator needs nothing (till only), and "Your own API" connects
// any local aggregator or bank by URL. Keys go to Vault and are never shown again.

type Partner = { code: string; name: string; countries: string[]; methods: string[]; adapter: string; website: string; note: string | null };
type Data = {
  connector: { provider: string; partner: string | null; mode: 'test' | 'live'; is_active: boolean; config: Record<string, string>; has_secret: boolean } | null;
  countries: string[];
  partners: Partner[];
};

// Gateways that keep two secrets together: the main secret box, then a second one
const TWO_KEYS: Record<string, { fields: [string, string]; first: string; second: string }> = {
  dlocal: { fields: ['trans_key', 'secret_key'], first: 'X-Trans-Key', second: 'Secret key' },
  paytr: { fields: ['merchant_key', 'merchant_salt'], first: 'Merchant key', second: 'Merchant salt' },
  bkash: { fields: ['password', 'app_secret'], first: 'Password', second: 'App secret' },
  paymob: { fields: ['secret_key', 'api_key'], first: 'Secret key', second: 'API key' }
};

const METHOD: Record<string, string> = { card_present: 'card reader', pay_link: 'pay link', qr: 'QR', wallet: 'wallet', mobile_money: 'mobile money' };

export default function CardConnector({ canManage }: { canManage: boolean }) {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState({ provider: 'test', partner: '', mode: 'test' as 'test' | 'live', key_id: '', create_url: '', status_url: '', auth_header: 'Authorization', secret: '',
    email: '', consumer_key: '', shortcode: '', kind: 'paybill', party_b: '', passkey: '', merchant_code: '', merchant_account: '', live_prefix: '',
    client_id: '', location_id: '', profile_id: '', region: 'sa', country: '', processing_channel_id: '',
    login: '', api_key: '', merchant_id: '', extra_secret: '',
    store_id: '', username: '', app_key: '', public_key: '', publishable_key: '', integration_id: '', paymob_region: 'egypt', contract_code: '', tmn_code: '', partner_code: '', access_key: '', collection_id: '', antom_region: 'sea', antom_method: 'ALIPAY_CN', settlement_currency: '', extra: {} as Record<string, string> });
  const { busy, run } = useSubmit();

  const load = () => rpc<Data>('commerce', 'card_connector').then((d) => {
    setData(d);
    const c = d.connector;
    if (c) setForm({ provider: c.provider, partner: c.partner || '', mode: c.mode, key_id: c.config.key_id || '', create_url: c.config.create_url || '', status_url: c.config.status_url || '', auth_header: c.config.auth_header || 'Authorization', secret: '',
      email: c.config.email || '', consumer_key: c.config.consumer_key || '', shortcode: c.config.shortcode || '', kind: c.config.kind || 'paybill', party_b: c.config.party_b || '', passkey: '',
      merchant_code: c.config.merchant_code || '', merchant_account: c.config.merchant_account || '', live_prefix: c.config.live_prefix || '',
      client_id: c.config.client_id || '', location_id: c.config.location_id || '', profile_id: c.config.profile_id || '', region: c.config.region || 'sa',
      country: c.config.country || '', processing_channel_id: c.config.processing_channel_id || '',
      login: c.config.login || '', api_key: c.config.api_key || '', merchant_id: c.config.merchant_id || '', extra_secret: '',
      store_id: c.config.store_id || '', username: c.config.username || '', app_key: c.config.app_key || '', public_key: c.config.public_key || '', publishable_key: c.config.publishable_key || '',
      integration_id: c.config.integration_id || '', paymob_region: c.config.region || 'egypt', contract_code: c.config.contract_code || '',
      tmn_code: c.config.tmn_code || '', partner_code: c.config.partner_code || '', access_key: c.config.access_key || '', collection_id: c.config.collection_id || '',
      antom_region: c.provider === 'antom' ? c.config.region || 'sea' : 'sea', antom_method: c.config.method || 'ALIPAY_CN', settlement_currency: c.config.settlement_currency || '', extra: EXTRA_SPEC[c.provider] ? { ...c.config } : {} });
  }).catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  const local = useMemo(() => {
    if (!data) return [];
    const mine = new Set(data.countries);
    // Built-in gateways (paste your keys) first, then the ones that need your own API
    return data.partners.filter((p) => p.countries.some((c) => mine.has(c)))
      .sort((a, b) => Number(a.adapter === 'custom') - Number(b.adapter === 'custom') || a.name.localeCompare(b.name));
  }, [data]);

  const choose = (p: Partner) => setForm((f) => ({ ...f, provider: p.adapter, partner: p.adapter === 'custom' ? p.code : '', secret: '', passkey: '' }));

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const config: Record<string, string> = form.provider === 'stripe' ? (form.publishable_key.trim() ? { publishable_key: form.publishable_key.trim() } : {})
          : form.provider === 'razorpay' ? { key_id: form.key_id.trim() }
          : form.provider === 'custom' ? { create_url: form.create_url.trim(), status_url: form.status_url.trim(), auth_header: form.auth_header.trim() || 'Authorization' }
          : form.provider === 'paystack' || form.provider === 'flutterwave' ? { email: form.email.trim() }
          : form.provider === 'mpesa' ? { consumer_key: form.consumer_key.trim(), shortcode: form.shortcode.trim(), kind: form.kind, ...(form.party_b.trim() ? { party_b: form.party_b.trim() } : {}) }
          : form.provider === 'sumup' ? { merchant_code: form.merchant_code.trim() }
          : form.provider === 'adyen' ? { merchant_account: form.merchant_account.trim(), ...(form.live_prefix.trim() ? { live_prefix: form.live_prefix.trim() } : {}) }
          : form.provider === 'paypal' ? { client_id: form.client_id.trim() }
          : form.provider === 'square' ? { location_id: form.location_id.trim() }
          : form.provider === 'tap' ? (form.email.trim() ? { email: form.email.trim() } : {})
          : form.provider === 'paytabs' ? { profile_id: form.profile_id.trim(), region: form.region }
          : form.provider === 'dlocal' ? { login: form.login.trim(), country: form.country.trim().toUpperCase() }
          : form.provider === 'iyzico' ? { api_key: form.api_key.trim() }
          : form.provider === 'paytr' ? { merchant_id: form.merchant_id.trim() }
          : form.provider === 'sslcommerz' ? { store_id: form.store_id.trim() }
          : form.provider === 'monnify' ? { api_key: form.api_key.trim(), contract_code: form.contract_code.trim() }
          : form.provider === 'pesapal' ? { consumer_key: form.consumer_key.trim() }
          : form.provider === 'vnpay' ? { tmn_code: form.tmn_code.trim() }
          : form.provider === 'twoc2p' ? { merchant_id: form.merchant_id.trim() }
          : form.provider === 'billplz' ? { collection_id: form.collection_id.trim() }
          : form.provider === 'tabby' ? { merchant_code: form.merchant_code.trim() }
          : EXTRA_SPEC[form.provider] ? Object.fromEntries(EXTRA_SPEC[form.provider].fields.map((f) => [f.key, String(form.extra[f.key] || f.options?.[0]?.value || '').trim()]).filter(([, v]) => v !== ''))
          : form.provider === 'antom' ? { client_id: form.client_id.trim(), region: form.antom_region, method: form.antom_method, ...(form.settlement_currency.trim() ? { settlement_currency: form.settlement_currency.trim().toUpperCase() } : {}) }
          : form.provider === 'momo' ? { partner_code: form.partner_code.trim(), access_key: form.access_key.trim() }
          : form.provider === 'bkash' ? { username: form.username.trim(), app_key: form.app_key.trim() }
          : form.provider === 'paymob' ? { public_key: form.public_key.trim(), integration_id: form.integration_id.trim(), region: form.paymob_region }
          : form.provider === 'checkout' ? { country: form.country.trim().toUpperCase(), ...(form.processing_channel_id.trim() ? { processing_channel_id: form.processing_channel_id.trim() } : {}) } : {};
        // M-Pesa keeps two secrets together; both are needed whenever one changes
        let secret: string | null = form.secret ? form.secret : null;
        if (form.provider === 'mpesa' && (form.secret || form.passkey)) {
          if (!form.secret || !form.passkey) throw new Error('Enter both the consumer secret and the passkey');
          secret = JSON.stringify({ consumer_secret: form.secret, passkey: form.passkey });
        }
        // dLocal and PayTR also keep two secrets together
        if (TWO_KEYS[form.provider] && (form.secret || form.extra_secret)) {
          if (!form.secret || !form.extra_secret) throw new Error('Enter both keys');
          const [a, b] = TWO_KEYS[form.provider].fields;
          secret = JSON.stringify({ [a]: form.secret.trim(), [b]: form.extra_secret.trim() });
        }
        await rpc('commerce', 'save_card_connector', {
          p_provider: form.provider, p_mode: form.provider === 'test' ? 'test' : form.mode, p_config: config,
          p_secret: secret, p_partner: form.provider === 'custom' && form.partner ? form.partner : null, p_active: true
        });
        toast.success('Card payments saved', { detail: form.provider === 'test' ? 'The till now runs card payments through the test simulator.' : `The till and your invoice pay links now take payments in ${form.mode} mode.` });
        setForm((f) => ({ ...f, secret: '', passkey: '', extra_secret: '' }));
        load();
      } catch (err: any) { toast.error('Couldn’t save card payments', { detail: err.message }); }
    });
  };

  const remove = () => run(async () => {
    if (!(await confirmDialog('Turn off card payments at the till? The saved key is deleted.'))) return;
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
          <h3 id="card-payments-title">Card payments: till and invoice links</h3>
          <p className="muted small">
            {c ? <>On: <strong>{c.provider === 'custom' ? `${partnerName(c.partner || 'custom')} (your own API)` : c.provider === 'test' ? 'Test simulator' : partnerName(c.provider)}</strong> in {c.mode} mode{c.has_secret ? ', key saved' : ''}.</>
              : 'Off. Customers can’t pay invoices online yet, and card payments at the till are recorded by hand.'}
            {' '}Your customers pay into your own gateway account; ErpJoy never holds the money.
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
                  <span className="muted small">{p.methods.map((m) => METHOD[m] || m).join(', ')}{p.adapter !== 'custom' ? ' · built in, paste your keys' : ' · connect with your own API'}</span>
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
                <option value="paystack">Paystack</option>
                <option value="flutterwave">Flutterwave</option>
                <option value="mpesa">M-Pesa (Daraja)</option>
                <option value="mercadopago">Mercado Pago</option>
                <option value="xendit">Xendit</option>
                <option value="moyasar">Moyasar</option>
                <option value="sumup">SumUp</option>
                <option value="adyen">Adyen</option>
                <option value="paypal">PayPal</option>
                <option value="mollie">Mollie</option>
                <option value="square">Square</option>
                <option value="tap">Tap Payments</option>
                <option value="paytabs">PayTabs</option>
                <option value="checkout">Checkout.com</option>
                <option value="dlocal">dLocal (Pakistan, Turkey and 35+ markets)</option>
                <option value="iyzico">iyzico (Turkey)</option>
                <option value="paytr">PayTR (Turkey)</option>
                <option value="sslcommerz">SSLCommerz (Bangladesh)</option>
                <option value="bkash">bKash (Bangladesh)</option>
                <option value="paymob">Paymob (Egypt, Gulf, Pakistan)</option>
                <option value="monnify">Monnify (Nigeria)</option>
                <option value="pesapal">Pesapal (Kenya and East Africa)</option>
                <option value="midtrans">Midtrans (Indonesia)</option>
                <option value="vnpay">VNPay (Vietnam)</option>
                <option value="momo">MoMo (Vietnam)</option>
                <option value="paymongo">PayMongo (Philippines)</option>
                <option value="twoc2p">2C2P (Thailand and South-East Asia)</option>
                <option value="billplz">Billplz (Malaysia)</option>
                <option value="hitpay">HitPay (Singapore, Malaysia, Philippines)</option>
                <option value="komoju">KOMOJU (Japan, South Korea)</option>
                <option value="tabby">Tabby (pay later: Saudi Arabia, UAE, Kuwait, Bahrain, Qatar)</option>
                <option value="tamara">Tamara (pay later: Saudi Arabia, UAE, Kuwait, Bahrain, Qatar, Oman)</option>
                <option value="antom">Alipay and Alipay+ wallets, through Antom (China and cross-border)</option>
                {EXTRA_SPECS.length > 0 && (
                  <optgroup label="More gateways">
                    {[...EXTRA_SPECS].sort((a, b) => a.name.localeCompare(b.name)).map((g) => <option key={g.code} value={g.code}>{g.name} ({g.where})</option>)}
                  </optgroup>
                )}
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
            {(form.provider === 'paystack' || form.provider === 'flutterwave') && <label>Email for receipts<input id="card-email" type="email" value={form.email} onChange={(e) => setForm({ ...form, email: e.target.value })} /></label>}
            {form.provider === 'mpesa' && (
              <>
                <label>Consumer key<input id="card-consumer-key" value={form.consumer_key} onChange={(e) => setForm({ ...form, consumer_key: e.target.value })} /></label>
                <label>Paybill or till<select id="card-kind" value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value })}><option value="paybill">Paybill</option><option value="till">Till (Buy Goods)</option></select></label>
                <label>Business shortcode<input id="card-shortcode" inputMode="numeric" placeholder={form.mode === 'test' ? '174379' : ''} value={form.shortcode} onChange={(e) => setForm({ ...form, shortcode: e.target.value })} /></label>
                {form.kind === 'till' && <label>Till number (if different)<input id="card-party-b" inputMode="numeric" value={form.party_b} onChange={(e) => setForm({ ...form, party_b: e.target.value })} /></label>}
                <label>Passkey<input id="card-passkey" type="password" autoComplete="off" placeholder={c?.has_secret && c.provider === 'mpesa' ? 'Saved. Type both to replace' : ''} value={form.passkey} onChange={(e) => setForm({ ...form, passkey: e.target.value })} /></label>
              </>
            )}
            {form.provider === 'sumup' && <label>Merchant code<input id="card-merchant-code" value={form.merchant_code} onChange={(e) => setForm({ ...form, merchant_code: e.target.value })} /></label>}
            {form.provider === 'adyen' && (
              <>
                <label>Merchant account<input id="card-merchant-account" value={form.merchant_account} onChange={(e) => setForm({ ...form, merchant_account: e.target.value })} /></label>
                {form.mode === 'live' && <label>Live URL prefix<input id="card-live-prefix" value={form.live_prefix} onChange={(e) => setForm({ ...form, live_prefix: e.target.value })} /></label>}
              </>
            )}
            {form.provider === 'paypal' && <label>Client id<input id="card-client-id" value={form.client_id} onChange={(e) => setForm({ ...form, client_id: e.target.value })} /></label>}
            {form.provider === 'square' && <label>Location id<input id="card-location-id" value={form.location_id} onChange={(e) => setForm({ ...form, location_id: e.target.value })} /></label>}
            {form.provider === 'tap' && <label>Fallback email for receipts (optional)<input id="card-email" type="email" value={form.email} onChange={(e) => setForm({ ...form, email: e.target.value })} /></label>}
            {form.provider === 'paytabs' && (
              <>
                <label>Profile id<input id="card-profile-id" inputMode="numeric" value={form.profile_id} onChange={(e) => setForm({ ...form, profile_id: e.target.value })} /></label>
                <label>Region<select id="card-region" value={form.region} onChange={(e) => setForm({ ...form, region: e.target.value })}>
                  <option value="sa">Saudi Arabia</option><option value="ae">UAE</option><option value="eg">Egypt</option><option value="om">Oman</option>
                  <option value="jo">Jordan</option><option value="iq">Iraq</option><option value="global">Global</option></select></label>
              </>
            )}
            {form.provider === 'checkout' && (
              <>
                <label>Your country (2 letters)<input id="card-country" maxLength={2} placeholder="AE" value={form.country} onChange={(e) => setForm({ ...form, country: e.target.value })} /></label>
                <label>Processing channel id (if you have one)<input id="card-channel" placeholder="pc_…" value={form.processing_channel_id} onChange={(e) => setForm({ ...form, processing_channel_id: e.target.value })} /></label>
              </>
            )}
            {form.provider === 'dlocal' && (
              <>
                <label>X-Login<input id="card-login" value={form.login} onChange={(e) => setForm({ ...form, login: e.target.value })} /></label>
                <label>Country you collect in (2 letters)<input id="card-country" maxLength={2} placeholder="PK" value={form.country} onChange={(e) => setForm({ ...form, country: e.target.value })} /></label>
              </>
            )}
            {form.provider === 'iyzico' && <label>API key<input id="card-api-key" placeholder={form.mode === 'test' ? 'sandbox-…' : ''} value={form.api_key} onChange={(e) => setForm({ ...form, api_key: e.target.value })} /></label>}
            {form.provider === 'paytr' && <label>Merchant id<input id="card-merchant-id" inputMode="numeric" value={form.merchant_id} onChange={(e) => setForm({ ...form, merchant_id: e.target.value })} /></label>}
            {form.provider === 'monnify' && (
              <>
                <label>API key<input id="card-api-key" placeholder={form.mode === 'test' ? 'MK_TEST_…' : 'MK_PROD_…'} value={form.api_key} onChange={(e) => setForm({ ...form, api_key: e.target.value })} /></label>
                <label>Contract code<input id="card-contract-code" inputMode="numeric" value={form.contract_code} onChange={(e) => setForm({ ...form, contract_code: e.target.value })} /></label>
              </>
            )}
            {form.provider === 'billplz' && <label>Collection id<input id="card-collection-id" value={form.collection_id} onChange={(e) => setForm({ ...form, collection_id: e.target.value })} /></label>}
            {form.provider === 'tabby' && <label>Merchant code<input id="card-merchant-code" value={form.merchant_code} onChange={(e) => setForm({ ...form, merchant_code: e.target.value })} /></label>}
            {EXTRA_SPEC[form.provider] && (
              <>
                {EXTRA_SPEC[form.provider].fields.map((f) => (
                  <label key={f.key}>{f.label}{f.optional ? ' (optional)' : ''}
                    {f.options ? (
                      <select value={form.extra[f.key] || f.options[0]?.value || ''} onChange={(e) => setForm({ ...form, extra: { ...form.extra, [f.key]: e.target.value } })}>
                        {f.options.map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}
                      </select>
                    ) : (
                      <input value={form.extra[f.key] || ''} placeholder={f.placeholder} onChange={(e) => setForm({ ...form, extra: { ...form.extra, [f.key]: e.target.value } })} />
                    )}
                    {f.help && <span className="small muted">{f.help}</span>}
                  </label>
                ))}
                {(EXTRA_SPEC[form.provider].secretHelp || EXTRA_SPEC[form.provider].testNote) && (
                  <p className="small muted" style={{ gridColumn: '1 / -1', margin: 0 }}>{[EXTRA_SPEC[form.provider].secretHelp, EXTRA_SPEC[form.provider].testNote].filter(Boolean).join(' ')}</p>
                )}
              </>
            )}
            {form.provider === 'antom' && (
              <>
                <label>Client id<input id="card-antom-client" placeholder={form.mode === 'test' ? 'SANDBOX_5Y…' : '5Y…'} value={form.client_id} onChange={(e) => setForm({ ...form, client_id: e.target.value })} /></label>
                <label>Antom region<select id="card-antom-region" value={form.antom_region} onChange={(e) => setForm({ ...form, antom_region: e.target.value })}>
                  <option value="sea">Asia (open-sea-global)</option><option value="na">North America, not US (open-na-global)</option>
                  <option value="de">Europe (open-de-global)</option><option value="us">United States (antglobal-us)</option></select></label>
                <label>Wallet shoppers pay with<select id="card-antom-method" value={form.antom_method} onChange={(e) => setForm({ ...form, antom_method: e.target.value })}>
                  <option value="ALIPAY_CN">Alipay (mainland China)</option><option value="ALIPAY_HK">AlipayHK</option><option value="GCASH">GCash (Philippines)</option>
                  <option value="DANA">DANA (Indonesia)</option><option value="KAKAOPAY">KakaoPay (South Korea)</option><option value="NAVERPAY">Naver Pay (South Korea)</option>
                  <option value="TOSSPAY">Toss Pay (South Korea)</option><option value="TRUEMONEY">TrueMoney (Thailand)</option><option value="RABBIT_LINE_PAY">Rabbit LINE Pay (Thailand)</option>
                  <option value="TNG">Touch 'n Go (Malaysia)</option><option value="BOOST">Boost (Malaysia)</option><option value="EZLINK">EZ-Link (Singapore)</option><option value="PAYPAY">PayPay (Japan)</option></select></label>
                <label>Settle in currency (optional)<input id="card-antom-settle" maxLength={3} placeholder="Same as the sale" value={form.settlement_currency} onChange={(e) => setForm({ ...form, settlement_currency: e.target.value.toUpperCase() })} /></label>
                <p className="small muted" style={{ gridColumn: '1 / -1', margin: 0 }}>In the Antom dashboard, generate an RSA key pair, upload the public key to Antom, and paste the private key below. It is stored in the vault and only used on our server to sign requests.</p>
              </>
            )}
            {form.provider === 'twoc2p' && <label>Merchant id<input id="card-merchant-id" value={form.merchant_id} onChange={(e) => setForm({ ...form, merchant_id: e.target.value })} /></label>}
            {form.provider === 'vnpay' && <label>Terminal code (TmnCode)<input id="card-tmn-code" value={form.tmn_code} onChange={(e) => setForm({ ...form, tmn_code: e.target.value })} /></label>}
            {form.provider === 'momo' && (
              <>
                <label>Partner code<input id="card-partner-code" value={form.partner_code} onChange={(e) => setForm({ ...form, partner_code: e.target.value })} /></label>
                <label>Access key<input id="card-access-key" value={form.access_key} onChange={(e) => setForm({ ...form, access_key: e.target.value })} /></label>
              </>
            )}
            {form.provider === 'pesapal' && <label>Consumer key<input id="card-consumer-key" value={form.consumer_key} onChange={(e) => setForm({ ...form, consumer_key: e.target.value })} /></label>}
            {form.provider === 'sslcommerz' && <label>Store id<input id="card-store-id" value={form.store_id} onChange={(e) => setForm({ ...form, store_id: e.target.value })} /></label>}
            {form.provider === 'bkash' && (
              <>
                <label>Username<input id="card-username" value={form.username} onChange={(e) => setForm({ ...form, username: e.target.value })} /></label>
                <label>App key<input id="card-app-key" value={form.app_key} onChange={(e) => setForm({ ...form, app_key: e.target.value })} /></label>
              </>
            )}
            {form.provider === 'paymob' && (
              <>
                <label>Public key<input id="card-public-key" value={form.public_key} onChange={(e) => setForm({ ...form, public_key: e.target.value })} /></label>
                <label>Card integration id<input id="card-integration-id" inputMode="numeric" value={form.integration_id} onChange={(e) => setForm({ ...form, integration_id: e.target.value })} /></label>
                <label>Region<select id="card-paymob-region" value={form.paymob_region} onChange={(e) => setForm({ ...form, paymob_region: e.target.value })}>
                  <option value="egypt">Egypt</option><option value="ksa">Saudi Arabia</option><option value="uae">UAE</option><option value="oman">Oman</option><option value="pakistan">Pakistan</option></select></label>
              </>
            )}
            {TWO_KEYS[form.provider] && (
              <label>{TWO_KEYS[form.provider].second}
                <input id="card-extra-secret" type="password" autoComplete="off" placeholder={c?.has_secret && c.provider === form.provider ? 'Saved. Type both to replace' : ''} value={form.extra_secret} onChange={(e) => setForm({ ...form, extra_secret: e.target.value })} />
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
              <label>{form.provider === 'custom' ? 'Auth header value' : form.provider === 'mpesa' ? 'Consumer secret' : form.provider === 'mercadopago' ? 'Access token' : form.provider === 'sumup' || form.provider === 'adyen' || form.provider === 'mollie' ? 'API key' : form.provider === 'paypal' ? 'Client secret' : form.provider === 'square' ? 'Access token' : form.provider === 'paytabs' ? 'Server key' : TWO_KEYS[form.provider] ? TWO_KEYS[form.provider].first : form.provider === 'sslcommerz' ? 'Store password' : form.provider === 'pesapal' ? 'Consumer secret' : form.provider === 'midtrans' ? 'Server key' : form.provider === 'vnpay' ? 'Hash secret' : form.provider === 'billplz' ? 'API secret key' : form.provider === 'hitpay' ? 'Business API key' : form.provider === 'tamara' ? 'API token' : form.provider === 'antom' ? 'Your RSA private key' : EXTRA_SPEC[form.provider]?.secretLabel || 'Secret key'}
                <input id="card-secret" type="password" autoComplete="off" placeholder={c?.has_secret && c.provider === form.provider ? 'Saved. Type a new one to replace it' : form.provider === 'stripe' ? `sk_${form.mode}_…` : ''}
                  value={form.secret} onChange={(e) => setForm({ ...form, secret: e.target.value })} />
              </label>
            )}
            {form.provider === 'stripe' && (
              <label style={{ gridColumn: '1 / -1' }}>Publishable key (optional)
                <input id="card-publishable-key" autoComplete="off" placeholder={`pk_${form.mode}_…`} value={form.publishable_key}
                  onChange={(e) => setForm({ ...form, publishable_key: e.target.value })} />
                <span className="muted small">Adds Apple Pay and Google Pay buttons to your online shop’s checkout. Find it in Stripe under Developers, API keys.</span>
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
          <p className="muted small">Keys are stored encrypted and are only used by our server to take payments. Start in test mode and pay one invoice link before going live. Card money is recorded on the invoice automatically once your gateway confirms it.</p>
          <div><button className="primary" disabled={busy}>Save card payments</button></div>
        </form>
      )}
      {!canManage && <p className="muted small">Only owners and admins can change card payments.</p>}
    </section>
  );
}
