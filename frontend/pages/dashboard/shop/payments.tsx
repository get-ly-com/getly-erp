import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import CardConnector from '@/components/CardConnector';
import CodRule from '@/components/CodRule';
import ErrorNotice from '@/components/ErrorNotice';
import { PayMethodsData, PayPreviewBadges } from '@/components/PayMethods';
import ShopNav from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import s from '@/styles/shop.module.css';

// Payments for online orders. Card payments go through the company's OWN gateway account, the same
// connector invoice "Pay now" links use (CardConnector, migration 953). Keys are kept in Vault.
export default function ShopPayments() {
  return <AppShell><PaymentsApp /></AppShell>;
}

function PaymentsApp() {
  const account = useAccount();
  const [settings, setSettings] = useState<any>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try {
      setSettings((await rpc('commerce', 'get_settings'))?.settings || {});
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head">
      <div>
        <h1>Payments</h1>
        <p className="muted">How shoppers pay for online orders. Cards go through your own gateway account, so the money lands with you, not with Get-ly.</p>
      </div>
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Payments didn’t load" message={error} onRetry={load} /></div>;
  if (!settings) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={4} columns={2} /></div>;

  const methods = [
    { name: 'Bank transfer', on: !!settings.bank_transfer, line: 'Shoppers see your bank details and pay you directly.' },
    { name: 'Pay on delivery', on: !!settings.pay_on_delivery, line: 'Cash or card when the order arrives.' }
  ];

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <section className="card" aria-labelledby="pm-other">
        <h2 id="pm-other" className={s.title}>Other ways to pay <Link href="/dashboard/shop/settings" className="small">Change in Shop settings</Link></h2>
        <ul className={s.rows}>
          {methods.map((m) => (
            <li key={m.name}><span><strong>{m.name}</strong><div className="muted small">{m.line}</div></span><span className={`badge ${m.on ? 'paid' : ''}`}>{m.on ? 'On' : 'Off'}</span></li>
          ))}
        </ul>
      </section>
      <ShopperView />
      <CodRule />
      <div id="card-payments"><CardConnector canManage={!!account?.isManager} /></div>
      <p className="muted small" style={{ margin: 0 }}>The same gateway takes card payments on invoice pay links and at the register. Each online order gets its own invoice in Accounting, so paid orders reconcile by themselves.</p>
    </div>
  );
}

// "What shoppers see": the ways to pay the product page and checkout show, by the same rules (migration 1514)
function ShopperView() {
  const [data, setData] = useState<PayMethodsData | null>(null);
  const [error, setError] = useState('');
  const [country, setCountry] = useState('');
  const load = useCallback(() => {
    setError('');
    rpc<PayMethodsData>('commerce', 'shop_payment_preview').then(setData).catch((err) => setError(err.message));
  }, []);
  useEffect(() => { load(); }, [load]);

  if (error) return <ErrorNotice title="The shopper preview didn’t load" message={error} onRetry={load} />;
  if (!data) return <section className="card"><SkeletonTable rows={2} columns={2} /></section>;
  const countries = data.card?.countries || [];
  let names: Intl.DisplayNames | null = null;
  try { names = new Intl.DisplayNames(['en'], { type: 'region' }); } catch { names = null; }
  const nameOf = (c: string) => names?.of(c) || c;
  return (
    <section className="card stack" aria-labelledby="pm-shopper">
      <div>
        <h2 id="pm-shopper" className={s.title}>What shoppers see</h2>
        <p className="muted small" style={{ margin: 0 }}>The “Ways to pay” row on every product page and the card option at checkout. Only what your gateway and settings really support is shown.</p>
      </div>
      <PayPreviewBadges data={data} country={country} />
      {data.card?.partner && <p className="small" style={{ margin: 0 }}>Card payments go through <strong>{data.card.partner.name}</strong>{countries.length ? `, which works in ${countries.length} ${countries.length === 1 ? 'country' : 'countries'}` : ''}.</p>}
      {countries.length > 0 && (
        <label className="small" style={{ display: 'grid', gap: 4, maxWidth: 320 }}>Preview for a shopper delivering to
          <select value={country} onChange={(e) => setCountry(e.target.value)}>
            <option value="">Any country (no country picked yet)</option>
            {countries.map((c) => <option key={c} value={c}>{nameOf(c)}</option>)}
            <option value="ZZ">Somewhere {data.card.partner?.name || 'the gateway'} doesn’t cover</option>
          </select>
        </label>
      )}
      {!data.card && data.card_off_reason && <p className="muted small" style={{ margin: 0 }}>Card isn’t shown yet. {data.card_off_reason} <a href="#card-payments">Connect a gateway below</a>.</p>}
      {!data.shop_open && <p className="muted small" style={{ margin: 0 }}>Your shop is closed, so nobody sees this yet. <Link href="/dashboard/shop/settings">Open it in Shop settings</Link>.</p>}
    </section>
  );
}
