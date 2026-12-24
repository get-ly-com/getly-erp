import { useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import Modal from '@/components/Modal';
import { day, money, payoutStatus } from '@/lib/partnerMoney';
import { METHODS, type PayoutMethod } from '@/lib/partnerWork';

export type PartnerPayout = { id: string; partner: string; amount: number; currency: string; status: string; created_at: string; paid_at: string | null };
type HowToPay = { method: PayoutMethod; account_name: string; details: string; changed_at: string };
type Props = { payouts: PartnerPayout[]; waiting?: string[]; onStart: (p: PartnerPayout) => Promise<boolean>; onPaid: (id: string) => Promise<unknown>; onNotSent: (id: string) => Promise<unknown>; howToPay?: (id: string) => Promise<HowToPay | null> };

// Payouts are sent from the bank, not from here. Starting one locks its amount, so a refund meanwhile comes off the next one.
export default function PartnerPayouts({ payouts, waiting = [], onStart, onPaid, onNotSent, howToPay }: Props) {
  const [shown, setShown] = useState<{ payout: PartnerPayout; how: HowToPay } | null>(null);
  const show = async (p: PartnerPayout) => { const how = await howToPay?.(p.id); if (how) setShown({ payout: p, how }); };
  const start = async (p: PartnerPayout) => {
    if (await confirmDialog(`Start paying ${money(p.amount, p.currency)} to ${p.partner}? This locks the amount. If a customer is refunded after this, it comes off the partner’s next payout.`, { confirmLabel: 'Start payment' })
      && await onStart(p)) await show(p);
  };
  const paid = async (p: PartnerPayout) => {
    if (await confirmDialog(`Mark ${money(p.amount, p.currency)} to ${p.partner} as paid? Do this only after you have sent the money.`, { confirmLabel: 'Mark as paid' })) onPaid(p.id);
  };
  const notSent = async (p: PartnerPayout) => {
    if (await confirmDialog(`Was the ${money(p.amount, p.currency)} to ${p.partner} not sent, or sent back by the bank? The commission goes back to wait for the next payout.`, { confirmLabel: 'It was not sent' })) onNotSent(p.id);
  };
  return (
    <section>
      <h2>Payouts</h2>
      <p className="muted">Start a payment to see how to pay the partner, send the money from your bank, then mark it as paid.</p>
      {waiting.length > 0 && <p role="status">Commission is ready for {waiting.join(', ')}, but they have not said how they want to be paid.</p>}
      <div style={{ overflowX: 'auto' }}><table>
        <thead><tr><th>Partner</th><th>Amount</th><th>Made on</th><th>Status</th><th /></tr></thead>
        <tbody>
          {payouts.length === 0 && <tr><td colSpan={5}>No payouts yet. Build payouts above once commission is ready to pay.</td></tr>}
          {payouts.map((p) => (
            <tr key={p.id}>
              <td>{p.partner}</td><td>{money(p.amount, p.currency)}</td><td>{day(p.created_at)}</td>
              <td>{p.status === 'paid' && p.paid_at ? `Paid ${day(p.paid_at)}` : payoutStatus(p.status)}</td>
              <td>{p.status === 'draft' && <button onClick={() => start(p)}>Start payment</button>}{p.status === 'approved' && <>{howToPay && <><button onClick={() => show(p)}>How to pay</button>{' '}</>}<button onClick={() => paid(p)}>Mark as paid</button>{' '}<button onClick={() => notSent(p)}>Not sent</button></>}</td>
            </tr>
          ))}
        </tbody>
      </table></div>
      {shown && (
        <Modal title={`Pay ${shown.payout.partner}`} onClose={() => setShown(null)}>
          <p>{money(shown.payout.amount, shown.payout.currency)} by {METHODS[shown.how.method]} to <b>{shown.how.account_name}</b></p>
          <p style={{ whiteSpace: 'pre-wrap', userSelect: 'all' }}>{shown.how.details}</p>
          <p className="muted">The partner last changed this on {day(shown.how.changed_at)}. If that is only a few days ago, call them before you pay.</p>
          <button onClick={() => setShown(null)}>Close</button>
        </Modal>
      )}
    </section>
  );
}
