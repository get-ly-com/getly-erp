import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import CardConnector from '@/components/CardConnector';
import CodRule from '@/components/CodRule';
import ErrorNotice from '@/components/ErrorNotice';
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
      <CodRule />
      <div id="card-payments"><CardConnector canManage={!!account?.isManager} /></div>
      <p className="muted small" style={{ margin: 0 }}>The same gateway takes card payments on invoice pay links and at the register. Each online order gets its own invoice in Accounting, so paid orders reconcile by themselves.</p>
    </div>
  );
}
