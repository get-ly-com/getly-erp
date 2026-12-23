import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import { formatDate } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/core.module.css';

// Public page a supplier opens from the private link on a purchase order. No account needed: the link is
// the key and shows only this order. The supplier accepts, rejects or proposes other quantities and ship
// dates per line, then can send their invoice number, which arrives as a draft bill for the buyer to match.

type Line = {
  po_line: number;
  description: string;
  quantity: number;
  unit_price: number;
  confirmed_qty: number | null;
  confirmed_date: string | null;
  line_status: string | null;
  note: string | null;
};
type Po = {
  company: string;
  supplier: string;
  po_number: string;
  order_date: string;
  expected_date: string | null;
  currency: string | null;
  amount: number;
  notes: string | null;
  ship_to?: string | null;
  payment_terms?: string | null;
  incoterm?: string | null;
  terms?: string | null;
  status: 'sent' | 'accepted' | 'rejected' | 'changes_proposed';
  supplier_note: string | null;
  responded_at: string | null;
  invoice_ref: string | null;
  invoice_date: string | null;
  can_invoice: boolean;
  lines: Line[];
};
type Answer = { status: 'accepted' | 'changed' | 'rejected'; quantity: string; date: string; note: string };

const call = async <T,>(name: string, args: Record<string, unknown>): Promise<T> => {
  const { data, error } = await getSupabase().schema('procure').rpc(name, args);
  if (error) throw new Error(error.message || 'That didn’t work. Please try again.');
  return data as T;
};
const msg = (err: unknown): string => (err instanceof Error ? err.message : String(err));
const todayIso = () => new Date(Date.now() - new Date().getTimezoneOffset() * 60000).toISOString().slice(0, 10);
const STATUS_TEXT: Record<Po['status'], string> = {
  sent: 'Waiting for your answer',
  accepted: 'You accepted this order',
  rejected: 'You turned this order down',
  changes_proposed: 'You proposed changes',
};

export default function SupplierPoAck() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [po, setPo] = useState<Po | null>(null);
  const [error, setError] = useState('');
  const [answers, setAnswers] = useState<Record<number, Answer>>({});
  const [note, setNote] = useState('');
  const [invoice, setInvoice] = useState({ ref: '', date: todayIso(), note: '' });
  const [done, setDone] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    if (!token) return;
    try {
      const data = await call<Po>('portal_po', { p_token: token });
      setPo(data);
      setNote(data.supplier_note || '');
      const fallback = data.expected_date && data.expected_date >= todayIso() ? data.expected_date : '';
      setAnswers(
        Object.fromEntries(
          data.lines.map((l) => [
            l.po_line,
            {
              status: (l.line_status as Answer['status']) || 'accepted',
              quantity: String(Number(l.confirmed_qty ?? l.quantity)),
              date: l.confirmed_date || fallback,
              note: l.note || '',
            },
          ]),
        ),
      );
    } catch (err) {
      setError(msg(err));
    }
  }, [token]);
  useEffect(() => {
    load();
  }, [load]);

  const set = (line: number, patch: Partial<Answer>) =>
    setAnswers({ ...answers, [line]: { ...answers[line], ...patch } });
  const locked = !!po?.invoice_ref;

  const send = (decision: 'accept' | 'reject' | 'propose') =>
    run(async () => {
      try {
        setError('');
        const lines = po!.lines.map((l) => {
          const a = answers[l.po_line];
          const changed = a.status === 'accepted' && Number(a.quantity) !== Number(l.quantity) ? 'changed' : a.status;
          return {
            po_line: l.po_line,
            status: decision === 'accept' ? (changed === 'rejected' ? 'rejected' : changed) : changed,
            quantity: a.quantity,
            date: a.date,
            note: a.note,
          };
        });
        const effective = decision === 'accept' && lines.some((l) => l.status !== 'accepted') ? 'propose' : decision;
        const res = await call<{ status: string }>('portal_po_ack', {
          p_token: token,
          p_data: { decision: effective, note, lines },
        });
        setDone(
          res.status === 'accepted'
            ? 'Thank you. The order is confirmed.'
            : res.status === 'rejected'
              ? 'The buyer has been told you can’t take this order.'
              : 'Your proposed changes were sent to the buyer.',
        );
        await load();
      } catch (err) {
        setError(msg(err));
      }
    });

  const sendInvoice = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        setError('');
        await call('portal_po_invoice', {
          p_token: token,
          p_data: { invoice_ref: invoice.ref, invoice_date: invoice.date, note: invoice.note },
        });
        setDone(`Invoice ${invoice.ref} sent. The buyer will match it to what they received.`);
        await load();
      } catch (err) {
        setError(msg(err));
      }
    });
  };

  const money = (n: number) =>
    Number(n || 0).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 });

  return (
    <main className={styles.portal}>
      <Head>
        <title>{po ? `Order ${po.po_number} from ${po.company}` : 'Purchase order'}</title>
        <meta name="robots" content="noindex" />
      </Head>
      {!po && !error && <p className="muted">Loading the order…</p>}
      {!po && error && (
        <div className="card">
          <h1>This link doesn’t work</h1>
          <p className="muted">{error}. Ask the buyer to send you a new link.</p>
        </div>
      )}
      {po && (
        <div className="stack">
          <header>
            <p className="muted small">Purchase order from {po.company}</p>
            <h1>{po.po_number}</h1>
            <p className="muted">
              For {po.supplier} · Ordered {formatDate(po.order_date)}
              {po.expected_date ? ` · Wanted by ${formatDate(po.expected_date)}` : ''}
            </p>
            {po.ship_to && <p className="wrap">Deliver to: {po.ship_to}</p>}
            {po.incoterm && <p>Delivery terms: {po.incoterm}</p>}
            {po.payment_terms && <p>Payment terms: {po.payment_terms}</p>}
            {po.notes && <p className="wrap">{po.notes}</p>}
            {po.terms && (
              <p className="muted small wrap" style={{ whiteSpace: 'pre-line' }}>
                {po.terms}
              </p>
            )}
          </header>

          <div className="card" role="status">
            <strong>{STATUS_TEXT[po.status]}</strong>
            {po.responded_at && <span className="muted small"> · {formatDate(po.responded_at)}</span>}
            {done && <p>{done}</p>}
            {locked && (
              <p className="muted small">
                Invoice {po.invoice_ref} was sent{po.invoice_date ? ` (dated ${formatDate(po.invoice_date)})` : ''}. To
                change anything now, contact the buyer.
              </p>
            )}
          </div>

          <div className="card table-wrap">
            <table>
              <thead>
                <tr>
                  <th>#</th>
                  <th>Item</th>
                  <th className="num">Ordered</th>
                  <th className="num">Unit price</th>
                  <th>Your answer</th>
                  <th className="num">You will send</th>
                  <th>Ship date</th>
                </tr>
              </thead>
              <tbody>
                {po.lines.map((l) => {
                  const a = answers[l.po_line];
                  if (!a) return null;
                  return (
                    <tr key={l.po_line}>
                      <td>{l.po_line}</td>
                      <td className="wrap">{l.description}</td>
                      <td className="num">{Number(l.quantity)}</td>
                      <td className="num">{money(l.unit_price)}</td>
                      <td>
                        <select
                          aria-label={`Answer for ${l.description}`}
                          disabled={locked}
                          value={a.status}
                          onChange={(e) => set(l.po_line, { status: e.target.value as Answer['status'] })}
                        >
                          <option value="accepted">Can supply</option>
                          <option value="changed">Change quantity or date</option>
                          <option value="rejected">Cannot supply</option>
                        </select>
                      </td>
                      <td className="num">
                        <input
                          aria-label={`Quantity you will send of ${l.description}`}
                          inputMode="decimal"
                          pattern="\d{1,9}(\.\d{1,4})?"
                          style={{ maxWidth: 100, textAlign: 'right' }}
                          disabled={locked || a.status === 'rejected'}
                          value={a.status === 'rejected' ? '0' : a.quantity}
                          onChange={(e) => set(l.po_line, { quantity: e.target.value, status: 'changed' })}
                        />
                      </td>
                      <td>
                        <input
                          aria-label={`Ship date for ${l.description}`}
                          type="date"
                          min={todayIso()}
                          disabled={locked || a.status === 'rejected'}
                          value={a.status === 'rejected' ? '' : a.date}
                          onChange={(e) => set(l.po_line, { date: e.target.value })}
                        />
                      </td>
                    </tr>
                  );
                })}
              </tbody>
              <tfoot>
                <tr>
                  <td colSpan={3}>
                    <strong>Order total</strong>
                  </td>
                  <td className="num">
                    <strong>{money(po.amount)}</strong>
                  </td>
                  <td colSpan={3}>{po.currency || ''}</td>
                </tr>
              </tfoot>
            </table>
          </div>

          {!locked && (
            <div className="card stack">
              <label>
                Note to the buyer
                <textarea
                  rows={3}
                  maxLength={1000}
                  value={note}
                  onChange={(e) => setNote(e.target.value)}
                  placeholder="Needed if you turn the order down"
                />
              </label>
              {error && <p className="error">{error}</p>}
              <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
                <button type="button" className="primary" disabled={busy} onClick={() => send('accept')}>
                  Confirm order
                </button>
                <button type="button" disabled={busy} onClick={() => send('propose')}>
                  Send proposed changes
                </button>
                <button type="button" disabled={busy} onClick={() => send('reject')}>
                  Cannot take this order
                </button>
              </div>
              <p className="muted small">
                If any line is changed or cannot be supplied, the buyer gets it as proposed changes.
              </p>
            </div>
          )}

          {po.can_invoice && (
            <form className="card form-grid" onSubmit={sendInvoice}>
              <h2>Send your invoice</h2>
              <label>
                Your invoice number
                <input
                  required
                  maxLength={60}
                  value={invoice.ref}
                  onChange={(e) => setInvoice({ ...invoice, ref: e.target.value })}
                />
              </label>
              <label>
                Invoice date
                <input
                  required
                  type="date"
                  max={todayIso()}
                  value={invoice.date}
                  onChange={(e) => setInvoice({ ...invoice, date: e.target.value })}
                />
              </label>
              <label>
                Note
                <input
                  maxLength={1000}
                  value={invoice.note}
                  onChange={(e) => setInvoice({ ...invoice, note: e.target.value })}
                />
              </label>
              <div>
                <button className="primary" disabled={busy}>
                  Send invoice
                </button>
              </div>
            </form>
          )}
          <p className="muted small">
            Sent through ErpJoy on behalf of {po.company}. Only people with this link can see this order.
          </p>
        </div>
      )}
    </main>
  );
}
