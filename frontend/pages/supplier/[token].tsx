import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { formatDate } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/core.module.css';

// Public page a supplier opens from the private link on a request for quotes. No account needed:
// the link itself is the key, and it only shows this one request. The quote lands in the buyer's
// comparison table (Inventory > Quotes) next to the other suppliers'.

type Rfq = {
  company: string; supplier: string; number: string | number; title: string; due_date: string | null; notes: string | null; open: boolean;
  lines: { id: string; line_no: number; description: string; quantity: number; unit_price: number | null }[];
  quote: { quote_ref: string | null; valid_until: string | null; lead_days: number | null; notes: string | null; total: number; received_on: string } | null;
};

const call = async (name: string, args: Record<string, unknown>) => {
  const { data, error } = await getSupabase().schema('procure').rpc(name, args);
  if (error) throw new Error(error.message || 'That didn’t work. Please try again.');
  return data;
};

export default function SupplierQuote() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [rfq, setRfq] = useState<Rfq | null>(null);
  const [error, setError] = useState('');
  const [sent, setSent] = useState<number | null>(null);
  const [form, setForm] = useState({ quote_ref: '', valid_until: '', lead_days: '', notes: '', prices: {} as Record<string, string> });
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!token) return;
    call('portal_rfq', { p_token: token })
      .then((data: Rfq) => {
        setRfq(data);
        setForm({
          quote_ref: data.quote?.quote_ref || '', valid_until: data.quote?.valid_until || '', lead_days: data.quote?.lead_days?.toString() || '', notes: data.quote?.notes || '',
          prices: Object.fromEntries(data.lines.map((l) => [l.id, l.unit_price === null || l.unit_price === undefined ? '' : String(Number(l.unit_price))]))
        });
      })
      .catch((err) => setError(err.message));
  }, [token]);

  const total = rfq ? rfq.lines.reduce((n, l) => n + (Number(form.prices[l.id]) || 0) * Number(l.quantity), 0) : 0;

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        setError('');
        const result = await call('portal_submit_quote', { p_token: token, p_data: {
          quote_ref: form.quote_ref, valid_until: form.valid_until, lead_days: form.lead_days, notes: form.notes,
          prices: rfq!.lines.map((l) => ({ rfq_line_id: l.id, unit_price: form.prices[l.id] }))
        } });
        setSent(Number(result?.total || 0));
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <main className={styles.portal}>
      <Head><title>{rfq ? `Quote for ${rfq.company}` : 'Send a quote'}</title><meta name="robots" content="noindex" /></Head>
      {!rfq && !error && <p className="muted">Loading the request…</p>}
      {!rfq && error && <div className="card"><h1>This link doesn’t work</h1><p className="muted">{error}. Ask the buyer to send you a new link.</p></div>}
      {rfq && (
        <form className="stack" onSubmit={submit}>
          <header>
            <p className="muted small">Request for quotes {rfq.number} from {rfq.company}</p>
            <h1>{rfq.title}</h1>
            <p className="muted">For {rfq.supplier}{rfq.due_date ? ` · Please reply by ${formatDate(rfq.due_date)}` : ''}</p>
            {rfq.notes && <p>{rfq.notes}</p>}
          </header>

          {!rfq.open && <div className="card"><strong>This request is closed.</strong> <span className="muted">Quotes can no longer be sent or changed.</span></div>}
          {sent !== null && (
            <div className="card" role="status">
              <strong>Quote sent to {rfq.company}</strong>
              <p className="muted small">Total {total.toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })}. You can change it with this same link while the request is open.</p>
            </div>
          )}

          <div className="card table-wrap">
            <table>
              <thead><tr><th>#</th><th>Item</th><th className="num">Quantity</th><th className="num">Your unit price</th><th className="num">Line total</th></tr></thead>
              <tbody>
                {rfq.lines.map((l) => (
                  <tr key={l.id}>
                    <td>{l.line_no}</td>
                    <td className="wrap">{l.description}</td>
                    <td className="num">{Number(l.quantity)}</td>
                    <td className="num">
                      <input id={`price-${l.id}`} aria-label={`Unit price for ${l.description}`} inputMode="decimal" pattern="\d{1,10}(\.\d{1,4})?" disabled={!rfq.open}
                        value={form.prices[l.id] || ''} onChange={(e) => setForm({ ...form, prices: { ...form.prices, [l.id]: e.target.value } })} style={{ maxWidth: 130, textAlign: 'right' }} />
                    </td>
                    <td className="num">{((Number(form.prices[l.id]) || 0) * Number(l.quantity)).toFixed(2)}</td>
                  </tr>
                ))}
              </tbody>
              <tfoot><tr><td colSpan={4}><strong>Total</strong></td><td className="num"><strong>{total.toFixed(2)}</strong></td></tr></tfoot>
            </table>
          </div>

          <div className="card form-grid">
            <label>Your reference<input id="quote-ref" maxLength={60} disabled={!rfq.open} value={form.quote_ref} onChange={(e) => setForm({ ...form, quote_ref: e.target.value })} /></label>
            <label>Valid until<input id="quote-valid" type="date" disabled={!rfq.open} value={form.valid_until} onChange={(e) => setForm({ ...form, valid_until: e.target.value })} /></label>
            <label>Delivery time (days)<input id="quote-lead" type="number" min="0" max="365" disabled={!rfq.open} value={form.lead_days} onChange={(e) => setForm({ ...form, lead_days: e.target.value })} /></label>
            <label>Notes<textarea id="quote-notes" rows={3} maxLength={1000} disabled={!rfq.open} value={form.notes} onChange={(e) => setForm({ ...form, notes: e.target.value })} /></label>
          </div>

          {error && <p className="error">{error}</p>}
          {rfq.open && <div><button className="primary" disabled={busy}>{rfq.quote || sent !== null ? 'Update quote' : 'Send quote'}</button></div>}
          <p className="muted small">Sent through Get-ly on behalf of {rfq.company}. Only people with this link can see this request.</p>
        </form>
      )}
    </main>
  );
}
