import { CSSProperties, useEffect, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Autopay on the subscription screen (migration 6970): the customer's saved card, charged on the company's own
// gateway. Staff never type a card: the customer adds it from their billing page, so the button copies that link.

const SECTION_STYLE: CSSProperties = { display: 'grid', gap: 12 };

const STATUS: Record<string, string> = { charging: 'Charging…', charged: 'Paid', needs_customer: 'Declined', failed: 'Failed' };

export default function SubscriptionAutopay({ subId, customerName, canEdit }: { subId: string; customerName: string; canEdit?: boolean }) {
  const [info, setInfo] = useState<any>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    rpc('billing', 'autopay_info', { p_sub: subId }).then(setInfo, (err: any) => setError(err.message));
  }, [subId]);

  const act = async (fn: () => Promise<any>, done: string) => {
    setBusy(true);
    try { setInfo(await fn()); toast.success(done); } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); } finally { setBusy(false); }
  };

  const copyCardLink = async () => {
    setBusy(true);
    try {
      const token = await rpc<string>('billing', 'portal_link', { p_sub: subId });
      await navigator.clipboard?.writeText(`${window.location.origin}/billing/${token}`);
      toast.success('Card link copied', { detail: `Send it to ${customerName}. They add their card on your payment provider’s secure page.` });
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };

  if (error) return null;
  if (!info) return null;
  const card = info.card;
  return (
    <section className="card" aria-labelledby="autopay-title" style={SECTION_STYLE}>
      <h2 id="autopay-title" style={{ margin: 0, fontSize: 'var(--text-md)' }}>Automatic payment</h2>
      {!info.gateway_can_save ? (
        <p className="muted small" style={{ margin: 0 }}>
          {info.gateway ? `${info.gateway} can’t save cards for later payments.` : 'Connect your own card payment provider (Stripe, Adyen, Tap or Mollie) in Shop settings to charge renewals automatically.'}
          {' '}Until then each bill is an invoice with a pay link.
        </p>
      ) : (
        <>
          <p style={{ margin: 0 }}>
            {card ? `${(card.brand || 'Card').toUpperCase()} ending ${card.last4 || '····'}${card.exp ? ` · expires ${card.exp}` : ''}` : 'No card saved yet.'}
            {card && !info.card_usable && <span className="muted small"> Saved on a different provider or mode, so it can’t be charged. Ask for the card again.</span>}
          </p>
          <p className="muted small" style={{ margin: 0 }}>
            {info.autopay ? (card && info.card_usable ? `Each bill is charged to this card on ${info.gateway}${info.gateway_mode === 'test' ? ' (test mode)' : ''}. Failed payments follow your retry rules.` : 'Bills are charged automatically once the customer saves a card.') : 'Automatic payment is off: bills go out as invoices with a pay link.'}
          </p>
          {!info.books_account_set && (
            <p className="small" role="alert" style={{ margin: 0 }}>
              No account is chosen for card payments in Accounting settings, so charges will be taken but held for review instead of marking invoices paid.
            </p>
          )}
          {canEdit && (
            <div className="form-actions">
              <button type="button" disabled={busy} onClick={copyCardLink}>{card ? 'Copy link to change card' : 'Copy link to add a card'}</button>
              <button type="button" disabled={busy} onClick={() => act(() => rpc('billing', 'set_autopay', { p_sub: subId, p_on: !info.autopay }), info.autopay ? 'Automatic payment off' : 'Automatic payment on')}>
                {info.autopay ? 'Turn off automatic payment' : 'Turn on automatic payment'}
              </button>
              {card && (
                <button type="button" disabled={busy} onClick={async () => {
                  if (await confirmDialog(`Remove ${customerName}’s saved card? Bills go back to invoices with a pay link.`)) act(() => rpc('billing', 'remove_card', { p_sub: subId }), 'Card removed');
                }}>Remove card</button>
              )}
            </div>
          )}
        </>
      )}
      {info.charges.length > 0 && (
        <table className="small">
          <thead><tr><th>Date</th><th>Invoice</th><th>Amount</th><th>Result</th></tr></thead>
          <tbody>
            {info.charges.map((c: any, i: number) => (
              <tr key={i}>
                <td>{formatDate(c.at)}</td>
                <td>{c.invoice_number}{c.try > 1 ? ` · try ${c.try}` : ''}</td>
                <td>{money(c.amount, c.currency)}</td>
                <td title={c.detail || ''}>{STATUS[c.status] || c.status}{c.detail ? `: ${c.detail}` : ''}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </section>
  );
}
