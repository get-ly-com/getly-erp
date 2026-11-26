import { FormEvent, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { amount, cents } from '@/components/ShopNav';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

// Refund or return items from an order (commerce.refund_order): credit note against the invoice, restock,
// and the money back as cash from the open till, card, bank transfer or store credit. Used by Orders and the Returns desk.
export default function RefundForm({ detail, onClose, onDone, preset, defaultMethod, defaultReason }: { detail: any; onClose: () => void; onDone: (result?: any) => void; preset?: Record<string, number>; defaultMethod?: string; defaultReason?: string }) {
  const o = detail.order;
  const cur = o.currency;
  const left = (l: any) => Number(l.quantity) - Number(l.returned);
  const [qty, setQty] = useState<Record<string, number>>(() => Object.fromEntries(detail.lines.map((l: any) => [l.id, preset ? Math.min(preset[l.id] || 0, left(l)) : left(l)])));
  const [shipping, setShipping] = useState(Number(o.shipping) > 0 && !o.shipping_refunded);
  const [restock, setRestock] = useState(true);
  const firstMethod = detail.payments[0]?.method;
  const [method, setMethod] = useState(defaultMethod || (firstMethod === 'card' || firstMethod === 'online' ? 'card' : firstMethod === 'bank' ? 'bank' : 'cash'));
  const [reason, setReason] = useState(defaultReason || '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  // Same sums the database does: a share of each line, the rest of the line on the last piece
  const estimate = cents(detail.lines.reduce((sum: number, l: any) => {
    const q = qty[l.id] || 0;
    if (!q) return sum;
    return sum + (Number(l.returned) + q === Number(l.quantity) ? Number(l.total) - Number(l.refunded) : cents(Number(l.total) * q / Number(l.quantity)));
  }, 0) + (shipping ? Number(o.shipping) : 0));
  const cap = cents(Number(o.paid_amount) - Number(o.refunded));
  const refund = Math.min(estimate, cap);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result = await rpc('commerce', 'refund_order', {
          p_order: o.id,
          p_data: { method, reason, restock, shipping, lines: Object.entries(qty).filter(([, q]) => q > 0).map(([line_id, quantity]) => ({ line_id, quantity })) }
        });
        toast.success(`Refunded ${amount(result.amount, cur)}`, { detail: method === 'store_credit' ? `Store credit balance is now ${amount(result.store_credit_balance, cur)}` : restock ? 'Returned items are back in stock' : 'Stock was not changed' });
        await onDone(result);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={`Refund ${o.channel === 'pos' ? 'sale' : 'order'} #${o.number}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Item</th><th className="num">Refund</th></tr></thead>
            <tbody>
              {detail.lines.map((l: any) => (
                <tr key={l.id}>
                  <td className="wrap">{l.name}<div className="muted small">{left(l)} of {l.quantity} can be refunded</div></td>
                  <td className="num">
                    <input type="number" min={0} max={left(l)} step={1} value={qty[l.id] ?? 0} disabled={left(l) === 0} style={{ width: 72 }}
                      onChange={(e) => setQty({ ...qty, [l.id]: Math.max(0, Math.min(left(l), Math.round(Number(e.target.value) || 0))) })} aria-label={`Refund quantity for ${l.name}`} />
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <div className="form-grid" style={{ marginTop: 12 }}>
          {Number(o.shipping) > 0 && !o.shipping_refunded && <label className={s.inlineCheck}><input type="checkbox" checked={shipping} onChange={(e) => setShipping(e.target.checked)} /> Refund shipping ({amount(o.shipping, cur)})</label>}
          <label className={s.inlineCheck}><input type="checkbox" checked={restock} onChange={(e) => setRestock(e.target.checked)} /> Put the items back in stock</label>
          <label>Money goes back by
            <select value={method} onChange={(e) => setMethod(e.target.value)}>
              <option value="cash">Cash from the register</option>
              <option value="card">Card</option>
              <option value="bank">Bank transfer</option>
              {o.customer_id && <option value="store_credit">Store credit for the customer</option>}
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Reason<input required maxLength={300} value={reason} onChange={(e) => setReason(e.target.value)} placeholder="e.g. damaged in transit" /></label>
        </div>
        <div className={s.totals} style={{ marginTop: 12 }}>
          <div className={s.grand}><span>Refund</span><span>{amount(refund, cur)}</span></div>
          {estimate > cap && <div className="muted small"><span>Capped at what was paid in money. Points used are not paid back.</span></div>}
        </div>
        <p className="muted small">A credit note is made against the invoice, so sales and tax go down by the same amount.</p>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy || refund <= 0}>Refund {amount(refund, cur)}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
