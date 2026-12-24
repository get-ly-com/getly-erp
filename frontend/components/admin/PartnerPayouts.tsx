import { confirmDialog } from '@/components/ConfirmDialog';
import { day, money } from '@/lib/partnerMoney';

export type PartnerPayout = { id: string; partner: string; amount: number; currency: string; status: string; created_at: string; paid_at: string | null };

// Payouts are sent from the bank, not from here. Marking one paid stops it being paid again.
export default function PartnerPayouts({ payouts, onPaid }: { payouts: PartnerPayout[]; onPaid: (id: string) => Promise<void> }) {
  const paid = async (p: PartnerPayout) => {
    if (await confirmDialog(`Mark ${money(p.amount, p.currency)} to ${p.partner} as paid? Do this only after you have sent the money.`, { confirmLabel: 'Mark as paid' })) onPaid(p.id);
  };
  return (
    <section>
      <h2>Payouts</h2>
      <p className="muted">Send the money from your bank, then mark it as paid here.</p>
      <div style={{ overflowX: 'auto' }}><table>
        <thead><tr><th>Partner</th><th>Amount</th><th>Made on</th><th>Status</th><th /></tr></thead>
        <tbody>
          {payouts.length === 0 && <tr><td colSpan={5}>No payouts yet. Build payouts above once commission is ready to pay.</td></tr>}
          {payouts.map((p) => (
            <tr key={p.id}>
              <td>{p.partner}</td><td>{money(p.amount, p.currency)}</td><td>{day(p.created_at)}</td>
              <td>{p.status === 'paid' && p.paid_at ? `Paid ${day(p.paid_at)}` : p.status}</td>
              <td>{['draft', 'approved'].includes(p.status) && <button onClick={() => paid(p)}>Mark as paid</button>}</td>
            </tr>
          ))}
        </tbody>
      </table></div>
    </section>
  );
}
