import { CSSProperties, FormEvent, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Account credit on the subscription screen (migration 6971): credit used up on the next bills, and credit notes
// that reduce one open bill. Plan-change credit and credit used on bills show in the same history.

const SECTION_STYLE: CSSProperties = { display: 'grid', gap: 12 };
const KIND: Record<string, string> = {
  added: 'Credit added', removed: 'Credit removed', credit_note: 'Credit note', used: 'Used on a bill', plan_change: 'From a plan change'
};

export default function SubscriptionCredit({ subId, canEdit }: { subId: string; canEdit?: boolean }) {
  const [info, setInfo] = useState<any>(null);
  const [mode, setMode] = useState<'' | 'credit' | 'note'>('');
  const [amount, setAmount] = useState('');
  const [reason, setReason] = useState('');
  const [invoice, setInvoice] = useState('');
  const [take, setTake] = useState(false);
  const [busy, setBusy] = useState(false);

  const load = () => rpc('billing', 'credit_info', { p_sub: subId }).then(setInfo, () => setInfo(null));
  useEffect(() => { load(); }, [subId]);

  const close = () => { setMode(''); setAmount(''); setReason(''); setInvoice(''); setTake(false); };

  const save = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true);
    try {
      const value = Number(amount);
      if (mode === 'credit') {
        await rpc('billing', 'adjust_credit', { p_sub: subId, p_amount: take ? -value : value, p_reason: reason });
        toast.success(take ? 'Credit removed' : 'Credit added', { detail: take ? undefined : 'It comes off the next bills automatically.' });
      } else {
        await rpc('billing', 'sub_credit_note', { p_sub: subId, p_invoice: invoice, p_amount: value, p_reason: reason });
        toast.success('Credit note issued', { detail: 'The bill’s balance is reduced and the books are updated.' });
      }
      close();
      await load();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };

  if (!info) return null;
  const cur = info.currency;
  const history: any[] = info.history || [];
  const invoices: any[] = info.open_invoices || [];
  return (
    <section className="card" aria-labelledby="credit-title" style={SECTION_STYLE}>
      <h2 id="credit-title" style={{ margin: 0, fontSize: 'var(--text-md)' }}>Credit</h2>
      <p style={{ margin: 0 }}><strong>{money(info.balance, cur)}</strong> <span className="muted small">comes off the next bills</span></p>

      {canEdit && !mode && (
        <div className="form-actions">
          <button type="button" className="small" onClick={() => setMode('credit')}>Add or remove credit</button>
          <button type="button" className="small" disabled={invoices.length === 0} title={invoices.length === 0 ? 'No unpaid bills' : undefined}
            onClick={() => { setMode('note'); setInvoice(invoices[0]?.id || ''); }}>Credit note on a bill</button>
        </div>
      )}

      {mode && (
        <form className="stack" onSubmit={save}>
          {mode === 'credit' ? (
            <label className="check"><input type="checkbox" checked={take} onChange={(e) => setTake(e.target.checked)} /> Remove credit instead of adding it</label>
          ) : (
            <label>Bill
              <select value={invoice} onChange={(e) => setInvoice(e.target.value)} required>
                {invoices.map((i) => <option key={i.id} value={i.id}>{i.number}: {money(i.owed, cur)} owed</option>)}
              </select>
            </label>
          )}
          <label>Amount ({cur})<input type="number" min="0.01" step="0.01" required value={amount} onChange={(e) => setAmount(e.target.value)} /></label>
          <label>Why<input required maxLength={500} value={reason} onChange={(e) => setReason(e.target.value)} placeholder="For example: two days of downtime" /></label>
          <div className="form-actions">
            <button className="primary small" disabled={busy}>{mode === 'credit' ? (take ? 'Remove credit' : 'Add credit') : 'Issue credit note'}</button>
            <button type="button" className="small ghost" onClick={close}>Cancel</button>
          </div>
        </form>
      )}

      {history.length > 0 && (
        <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
          {history.slice(0, 8).map((h, i) => (
            <li key={i}>
              {formatDate(h.at)}: {KIND[h.kind] || h.kind} {money(Math.abs(h.amount), cur)}
              {h.invoice_number ? ` (${h.invoice_number})` : ''}{h.reason && h.kind !== 'used' ? <span className="muted"> · {h.reason}</span> : null}
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}
