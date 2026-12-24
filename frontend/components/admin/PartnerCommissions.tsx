import { useState } from 'react';
import Modal from '@/components/Modal';
import { type LineStatus, day, lineStatus, money } from '@/lib/partnerMoney';

export type CommissionLine = {
  id: string; partner: string; customer: string; paid_on: string; paid_amount: number; rate_pct: number; amount: number; currency: string;
  payable_at: string; status: LineStatus; cancelled_reason: string | null; correction?: boolean; payout_status: string | null;
};
const canCancel = (l: CommissionLine) => l.amount > 0 && !l.correction && ['accrued', 'approved'].includes(l.status) && (!l.payout_status || l.payout_status === 'draft');

// One line for each customer payment. A refund made on the Money page lowers it by itself; one made in Stripe does not.
export default function PartnerCommissions({ lines, onCancel }: { lines: CommissionLine[]; onCancel: (id: string, reason: string) => Promise<unknown> }) {
  const [open, setOpen] = useState<CommissionLine | null>(null);
  const [reason, setReason] = useState('');
  return (
    <section>
      <h2>Commission</h2>
      <p className="muted">One line for each customer payment. A refund you make on the Money page is taken off by itself, or off the next payout if the partner was already paid. If you refund a customer in Stripe instead, cancel the line here before its 30 days end.</p>
      <div style={{ overflowX: 'auto' }}><table>
        <thead><tr><th>Partner</th><th>Customer</th><th>Paid on</th><th>Customer paid</th><th>Commission</th><th>Status</th><th /></tr></thead>
        <tbody>
          {lines.length === 0 && <tr><td colSpan={7}>No commission yet. It starts when a partner’s customer pays.</td></tr>}
          {lines.map((l) => (
            <tr key={l.id}>
              <td>{l.partner}</td><td>{l.customer}</td><td>{day(l.paid_on)}</td><td>{money(l.paid_amount, l.currency)}</td>
              <td>{money(l.amount, l.currency)} <small className="muted">{l.rate_pct}%</small></td>
              <td>{lineStatus(l)}{l.cancelled_reason && <><br /><small className="muted">{l.cancelled_reason}</small></>}</td>
              <td>{canCancel(l) && <button className="danger" onClick={() => { setReason(''); setOpen(l); }}>Cancel</button>}</td>
            </tr>
          ))}
        </tbody>
      </table></div>
      {open && (
        <Modal title="Cancel this commission?" onClose={() => setOpen(null)}>
          <form onSubmit={(e) => { e.preventDefault(); setOpen(null); onCancel(open.id, reason); }} style={{ display: 'grid', gap: 12 }}>
            <p>{open.partner} will not get {money(open.amount, open.currency)} for {open.customer}. This can’t be undone.</p>
            <label>Reason<input required maxLength={300} placeholder="Customer refunded" value={reason} onChange={(e) => setReason(e.target.value)} /></label>
            <div style={{ display: 'flex', gap: 8 }}><button type="submit" className="danger">Cancel commission</button><button type="button" onClick={() => setOpen(null)}>Keep it</button></div>
          </form>
        </Modal>
      )}
    </section>
  );
}
