import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

// What still needs doing before card payments, refunds and disputes land in the books by themselves (migration 6973)
export default function SubscriptionSetupCheck({ canManage }: { canManage?: boolean }) {
  const [info, setInfo] = useState<any>(null);
  const [account, setAccount] = useState('');
  const [busy, setBusy] = useState(false);
  const load = () => rpc<any>('billing', 'setup_check').then((d) => { setInfo(d); setAccount(d?.accounts?.[0]?.id || ''); }, () => setInfo(null));
  useEffect(() => { load(); }, []);

  if (!info || !info.gateway) return null;
  const needsAccount = !info.card_account;
  const needsHook = !info.webhook && Number(info.card_subscriptions) > 0;
  if (!needsAccount && !needsHook) return null;

  const save = async () => {
    setBusy(true);
    try { await rpc('accounting', 'set_online_payment_account', { p_account: account }); toast.success('Saved'); await load(); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); } finally { setBusy(false); }
  };
  return (
    <section className="card" role="status" style={{ display: 'grid', gap: 10 }} aria-labelledby="setup-title">
      <h2 id="setup-title" style={{ margin: 0, fontSize: 'var(--text-md)' }}>Finish setting up card payments</h2>
      {needsAccount && (
        <div style={{ display: 'grid', gap: 6 }}>
          <p className="small" style={{ margin: 0 }}>Choose the bank account your payment provider pays into. Until then, card payments and refunds are not booked in your accounts.</p>
          {canManage ? (
            info.accounts.length === 0 ? <p className="muted small" style={{ margin: 0 }}>Add a bank account in Accounting first.</p> : (
              <div style={{ display: 'flex', gap: 8, alignItems: 'end' }}>
                <label>Bank account
                  <select value={account} onChange={(e) => setAccount(e.target.value)}>{info.accounts.map((a: any) => <option key={a.id} value={a.id}>{a.name}</option>)}</select>
                </label>
                <button type="button" className="small primary" disabled={busy || !account} onClick={save}>Use this account</button>
              </div>
            )
          ) : <p className="muted small" style={{ margin: 0 }}>Ask an owner or admin to choose it.</p>}
        </div>
      )}
      {needsHook && (
        <p className="small" style={{ margin: 0 }}>
          No update has arrived from your payment provider yet. Add the webhook address from <a href="/dashboard/subscriptions/recovery">Recovery</a> so refunds, disputes and bank debits reach ErpJoy.
        </p>
      )}
    </section>
  );
}
