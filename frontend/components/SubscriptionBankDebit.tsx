import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

// Bank debits customers can choose instead of a card (migration 6972), through the company's own Stripe account.
// A bank debit takes a few days: the bill stays open until Stripe's webhook says the money arrived.
const METHODS: { id: string; label: string; currency: string }[] = [
  { id: 'sepa_debit', label: 'SEPA Direct Debit', currency: 'EUR' },
  { id: 'us_bank_account', label: 'US bank account (ACH)', currency: 'USD' },
  { id: 'bacs_debit', label: 'Bacs Direct Debit', currency: 'GBP' },
  { id: 'au_becs_debit', label: 'BECS Direct Debit', currency: 'AUD' }
];

export default function SubscriptionBankDebit({ canEdit }: { canEdit?: boolean }) {
  const [info, setInfo] = useState<any>(null);
  const [busy, setBusy] = useState(false);
  useEffect(() => { rpc<any>('billing', 'bank_debit_info').then(setInfo, () => setInfo(null)); }, []);
  if (!info) return null;
  const on: string[] = info.methods || [];
  const toggle = async (id: string) => {
    setBusy(true);
    try {
      setInfo(await rpc<any>('billing', 'bank_debit_save', { p_methods: on.includes(id) ? on.filter((m) => m !== id) : [...on, id] }));
      toast.success('Saved');
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); } finally { setBusy(false); }
  };
  return (
    <section className="card" style={{ display: 'grid', gap: 10, maxWidth: 720 }} aria-labelledby="bank-title">
      <h2 id="bank-title" style={{ margin: 0, fontSize: 'var(--text-md)' }}>Bank debits</h2>
      <p className="muted" style={{ margin: 0 }}>Let customers pay from their bank account instead of a card. Each one works for subscriptions in its own currency, through your own Stripe account. Turn them on in Stripe too.</p>
      {!info.stripe && <p className="small" style={{ margin: 0 }}>Connect your Stripe account in Shop settings first.</p>}
      {METHODS.map((m) => (
        <label key={m.id} className="check">
          <input type="checkbox" checked={on.includes(m.id)} disabled={!canEdit || busy || (!info.stripe && !on.includes(m.id))} onChange={() => toggle(m.id)} />
          {' '}{m.label} <span className="muted small">({m.currency})</span>
        </label>
      ))}
      {on.length > 0 && !info.hook_ready && (
        <p className="small" role="status" style={{ margin: 0 }}>Bank debits need the webhook from the Recovery screen, so ErpJoy hears when the money arrives. Until then they stay pending.</p>
      )}
      {Number(info.pending) > 0 && <p className="small" style={{ margin: 0 }}>{info.pending} bank debit{info.pending === 1 ? '' : 's'} waiting for the bank.</p>}
    </section>
  );
}
