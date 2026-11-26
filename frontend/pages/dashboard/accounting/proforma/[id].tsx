import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { Amount, styles } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import Skeleton, { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, queryId, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { INCOTERMS, PF_PILL, PF_STATUS, SHIPPING, termsText } from '@/lib/proforma';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// One proforma invoice, laid out like the invoice so it prints the same way.
// Advances are a record of money received; they reach the ledger only when the proforma is converted.

export default function Proforma() {
  return <AppShell><ProformaDocument /></AppShell>;
}

function ProformaDocument() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const [pf, setPf] = useState<any>(null);
  const [options, setOptions] = useState<{ cash_accounts: { id: string; name: string }[]; can_edit: boolean; can_manage: boolean } | null>(null);
  const [error, setError] = useState('');
  const [advance, setAdvance] = useState<any>(null);
  const [convert, setConvert] = useState<any>(null);
  const [deleting, setDeleting] = useState(false);
  // The reason typed in the Cancel dialog; null while the dialog is closed
  const [cancelling, setCancelling] = useState<string | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setPf(await rpc('accounting', 'get_proforma', { p_id: id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    if (!id) return;
    load();
    rpc<any>('accounting', 'proforma_overview')
      .then((o) => setOptions({ cash_accounts: o.cash_accounts, can_edit: o.can_edit, can_manage: o.can_manage }))
      .catch(() => setOptions({ cash_accounts: [], can_edit: false, can_manage: false }));
  }, [id]);

  const act = (question: string | null, action: () => Promise<unknown>, title: string, detail?: string) => run(async () => {
    if (question && !(await confirmDialog(question))) return;
    try {
      await action();
      await load();
      toast.success(title, { detail });
    } catch (err: any) {
      setError(err.message);
    }
  });

  if (error && !pf) return <ErrorNotice title="Proforma didn’t load" message={error} onRetry={load} />;
  if (!pf) return (
    <div className="stack" role="status" aria-label="Loading proforma">
      <div className="page-head"><Skeleton width={90} height={14} /><Skeleton width={180} height={34} radius={8} /></div>
      <div className="card document"><SkeletonText lines={6} /></div>
    </div>
  );

  const cur = pf.currency;
  const foreign = cur !== pf.base_currency;
  const live = (pf.advances || []).filter((a: any) => !a.voided_at);
  const held = Number(pf.advance_received);
  const editable = options?.can_edit && !['converted', 'cancelled'].includes(pf.status);
  const canConvert = options?.can_edit && !['converted', 'cancelled'].includes(pf.status);
  const incoterm = INCOTERMS.find((t) => t.id === pf.incoterm)?.label;
  const ship = SHIPPING.find((t) => t.id === pf.shipping_method)?.label;
  const hasExport = pf.incoterm || pf.country_of_origin || pf.port_of_loading || pf.port_of_discharge || pf.shipping_method
    || (pf.line_items || []).some((l: any) => l.hs_code);

  // Asked in a dialog on the page, like Delete: browsers can block window.prompt
  const cancel = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('accounting', 'cancel_proforma', { p_id: pf.id, p_reason: (cancelling || '').trim() });
        setCancelling(null);
        await load();
        toast.success(`${pf.number} cancelled`);
      } catch (err: any) { setError(err.message); }
    });
  };

  const voidAdvance = (a: any) => run(async () => {
    const reason = window.prompt(`Void the advance of ${money(a.amount, cur)}? Say why, for example entered twice or returned to the customer.`);
    if (!reason) return;
    try {
      await rpc('accounting', 'void_proforma_advance', { p_advance: a.id, p_reason: reason });
      await load();
      toast.success('Advance voided');
    } catch (err: any) { setError(err.message); }
  });

  // Asked in a dialog on the page: browsers can block window.confirm, and then Delete did nothing
  const remove = () => run(async () => {
    try {
      await rpc('accounting', 'delete_proforma', { p_id: pf.id });
      setDeleting(false);
      toast.success(`${pf.number} deleted`);
      router.push('/dashboard/accounting/proforma');
    } catch (err: any) { setError(err.message); }
  });

  const saveAdvance = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('accounting', 'record_proforma_advance', { p_id: pf.id, p_data: advance });
        setAdvance(null);
        await load();
        toast.success('Advance recorded', { detail: 'It goes on the invoice as a payment when you convert. Nothing is posted yet.' });
      } catch (err: any) { setError(err.message); }
    });
  };

  const saveConvert = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const res = await rpc<any>('accounting', 'convert_proforma', { p_id: pf.id, p_data: convert });
        setConvert(null);
        toast.success(`${res.invoice_number} created`, {
          detail: Number(res.advance_applied) > 0 ? `${money(res.advance_applied, cur)} of advance applied as a payment.` : res.sent ? 'The invoice is posted.' : 'The invoice is a draft.'
        });
        router.push(`/dashboard/accounting/invoice/${res.invoice_id}`);
      } catch (err: any) { setError(err.message); }
    });
  };

  const due = (() => {
    const d = new Date(`${today()}T00:00:00`);
    d.setDate(d.getDate() + Number(pf.due_days || 0));
    return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
  })();

  return (
    <div className="stack">
      <div className="page-head no-print">
        <div className="row-actions">
          <Link href="/dashboard/accounting/proforma">← Proforma invoices</Link>
          <span className={`badge ${PF_PILL[pf.status] || ''}`}>{PF_STATUS[pf.status] || pf.status}</span>
        </div>
        <div className="row-actions">
          {pf.invoice_id && <Link className="button" href={`/dashboard/accounting/invoice/${pf.invoice_id}`}>Open {pf.invoice_number}</Link>}
          {editable && <Link className="button" href={`/dashboard/accounting/proforma?edit=${pf.id}`}>Edit</Link>}
          {options?.can_edit && pf.status === 'draft' && (
            <button disabled={busy} onClick={() => act(null, () => rpc('accounting', 'set_proforma_status', { p_id: pf.id, p_status: 'sent' }), `${pf.number} marked as sent`)}>Mark as sent</button>
          )}
          {options?.can_edit && ['draft', 'sent'].includes(pf.status) && (
            <button disabled={busy} onClick={() => act(null, () => rpc('accounting', 'set_proforma_status', { p_id: pf.id, p_status: 'accepted' }), `${pf.number} accepted`)}>Customer accepted</button>
          )}
          {options?.can_edit && !['converted', 'cancelled'].includes(pf.status) && Number(pf.total) > held && (
            <button disabled={busy} onClick={() => setAdvance({ amount: String(Math.max(0, Math.min(Number(pf.advance_due) || Number(pf.total), Number(pf.total)) - held).toFixed(2)), received_on: today(), account_id: options?.cash_accounts[0]?.id || '', exchange_rate: '', reference: '' })}>Record advance</button>
          )}
          {canConvert && (
            <button className="primary" disabled={busy} onClick={() => setConvert({ invoice_date: today(), due_date: due, send: true, exchange_rate: '' })}>Convert to invoice</button>
          )}
          {options?.can_edit && pf.status === 'cancelled' && (
            <button disabled={busy} onClick={() => act(null, () => rpc('accounting', 'set_proforma_status', { p_id: pf.id, p_status: 'draft' }), `${pf.number} reopened as a draft`)}>Reopen</button>
          )}
          {options?.can_edit && !['converted', 'cancelled'].includes(pf.status) && live.length === 0 && (
            <button className="danger" disabled={busy} onClick={() => { setError(''); setCancelling(''); }}>Cancel proforma</button>
          )}
          {options?.can_edit && (['draft', 'expired'].includes(pf.status) || (pf.status === 'cancelled' && options.can_manage)) && live.length === 0 && (
            <button className="danger" disabled={busy} onClick={() => { setError(''); setDeleting(true); }}>Delete</button>
          )}
          <button className="primary always" onClick={() => window.print()}>Print or save as PDF</button>
        </div>
      </div>

      <div className="no-print"><ErrorNotice message={error} onRetry={load} /></div>

      {pf.status === 'paid' && (
        <div className={`card no-print ${styles.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul><li>{money(held, cur)} has been received but is not in the books yet. Convert to invoice to post the sale and the payment together.</li></ul>
        </div>
      )}
      {pf.expiring_soon && (
        <div className={`card no-print ${styles.attention}`} role="note">
          <ul><li>This proforma expires on {formatDate(pf.valid_until)}. Edit it to extend the date if the customer needs more time.</li></ul>
        </div>
      )}

      <div className="card document">
        <div className="document-head">
          <div>
            <h1>{pf.company}</h1>
            <p className="muted">Proforma invoice</p>
          </div>
          <div className="document-meta">
            <div><strong>{pf.number}</strong></div>
            <div>Date {formatDate(pf.issue_date)}</div>
            <div>Valid until {formatDate(pf.valid_until)}</div>
            <div>Currency {cur}</div>
            {pf.quote_number && <div>Quote {pf.quote_number}</div>}
            {pf.order_number && <div>Order {pf.order_number}</div>}
          </div>
        </div>

        <div>
          <div className="muted">Bill to</div>
          <div>{pf.customer_name}</div>
          {pf.customer_address && <div className="wrap" style={{ whiteSpace: 'pre-line' }}>{pf.customer_address}</div>}
          {pf.customer_email && <div>{pf.customer_email}</div>}
          {pf.customer_tax_number && <div>Tax number {pf.customer_tax_number}</div>}
        </div>

        <div className="table-wrap">
          <table>
            <thead>
              <tr><th>Description</th><th className="num">Quantity</th><th className="num">Price</th><th className="num">Discount</th><th className="num">Tax</th><th className="num">Amount</th></tr>
            </thead>
            <tbody>
              {pf.line_items.map((line: any, index: number) => (
                <tr key={index}>
                  <td className="wrap">{line.description}
                    {(line.hs_code || line.origin) && <div className="muted">{line.hs_code ? `HS ${line.hs_code}` : ''}{line.hs_code && line.origin ? ' · ' : ''}{line.origin ? `Origin ${line.origin}` : ''}</div>}</td>
                  <td className="num">{Number(line.quantity)}{line.unit ? ` ${line.unit}` : ''}</td>
                  <td className="num"><Amount value={line.unit_price} currency={cur} /></td>
                  <td className="num">{Number(line.discount) ? `${Number(line.discount)}%` : ''}</td>
                  <td className="num">{line.tax_rate ? line.tax_rate : ''}</td>
                  <td className="num"><Amount value={line.net} currency={cur} /></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>

        <div className="document-totals">
          <div><span>Subtotal</span><span>{money(pf.subtotal, cur)}</span></div>
          {Number(pf.tax_amount) > 0 && <div><span>Tax</span><span>{money(pf.tax_amount, cur)}</span></div>}
          <div className="due"><span>Total</span><Amount value={pf.total} currency={cur} strong /></div>
          {Number(pf.advance_due) > 0 && <div><span>Advance requested</span><span>{money(pf.advance_due, cur)}</span></div>}
          {held > 0 && <div><span>Advance received</span><span>{money(held, cur)}</span></div>}
        </div>

        <div>
          <div className="muted">Payment terms</div>
          <div className="wrap">{termsText(pf)}</div>
        </div>

        {hasExport && (
          <div>
            <div className="muted">Shipping</div>
            {incoterm && <div>{incoterm}{pf.incoterm_place ? `, ${pf.incoterm_place}` : ''} (Incoterms 2020)</div>}
            {pf.country_of_origin && <div>Country of origin {pf.country_of_origin}</div>}
            {ship && <div>By {ship.toLowerCase()}</div>}
            {pf.port_of_loading && <div>Port of loading {pf.port_of_loading}</div>}
            {pf.port_of_discharge && <div>Port of discharge {pf.port_of_discharge}</div>}
          </div>
        )}

        {pf.bank_details && (
          <div>
            <div className="muted">Pay to</div>
            <div className="wrap" style={{ whiteSpace: 'pre-line' }}>{pf.bank_details}</div>
            <div className="muted">Quote {pf.number} as the payment reference.</div>
          </div>
        )}

        {pf.notes && <p className="wrap" style={{ whiteSpace: 'pre-line' }}>{pf.notes}</p>}
        <p className="muted">This proforma is not a tax invoice. The final invoice follows on shipment or delivery.</p>
      </div>

      {(pf.advances || []).length > 0 && (
        <div className="card table-wrap no-print">
          <h2>Advances</h2>
          <p className="muted">Money received against this proforma. It is kept off the ledger until you convert, then each advance becomes a payment on the invoice, dated the day it arrived.</p>
          <table className={styles.collapse}>
            <thead><tr><th>Received</th><th className={styles.lo}>Into</th><th className={styles.lo}>Reference</th><th className="num">Amount</th><th /></tr></thead>
            <tbody>
              {pf.advances.map((a: any) => (
                <tr key={a.id}>
                  <td>{formatDate(a.received_on)}{foreign && a.exchange_rate && <div className="muted">Rate {Number(a.exchange_rate)}</div>}</td>
                  <td className={styles.lo}>{a.account}</td>
                  <td className={`wrap ${styles.lo}`}>{a.reference || '—'}{a.voided_at && <div className="muted">Void: {a.void_reason}</div>}</td>
                  <td className="num"><Amount value={a.amount} currency={cur} dim={Boolean(a.voided_at)} /></td>
                  <td className="num">
                    {a.voided_at ? <span className="badge void">Void</span>
                      : a.payment_id ? <span className="badge posted">On the invoice</span>
                      : options?.can_edit && <button className="small danger" disabled={busy} onClick={() => voidAdvance(a)}>Void</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {pf.status === 'cancelled' && pf.cancel_reason && <div className="card no-print"><p className="muted">Cancelled: {pf.cancel_reason}</p></div>}

      {advance && (
        <Modal title={`Advance on ${pf.number}`} onClose={() => setAdvance(null)}>
          <form onSubmit={saveAdvance}>
            <p className="muted">Total {money(pf.total, cur)}, received so far {money(held, cur)}. Nothing is posted until you convert to invoice.</p>
            <div className="form-grid">
              <label>Amount ({cur})<input required type="number" min="0.01" step="0.01" max={(Number(pf.total) - held).toFixed(2)} value={advance.amount} onChange={(e) => setAdvance({ ...advance, amount: e.target.value })} /></label>
              <label>Received on<input required type="date" max={today()} value={advance.received_on} onChange={(e) => setAdvance({ ...advance, received_on: e.target.value })} /></label>
              <label>Went into
                <select required value={advance.account_id} onChange={(e) => setAdvance({ ...advance, account_id: e.target.value })}>
                  {(options?.cash_accounts || []).map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
                </select>
              </label>
              {foreign && (
                <label>Rate that day (1 {cur} in {pf.base_currency})<input required type="number" min="0.00000001" step="any" value={advance.exchange_rate} onChange={(e) => setAdvance({ ...advance, exchange_rate: e.target.value })} /></label>
              )}
              <label>Reference<input maxLength={200} placeholder="Bank transfer or LC reference" value={advance.reference} onChange={(e) => setAdvance({ ...advance, reference: e.target.value })} /></label>
            </div>
            <ErrorNotice message={error} />
            <div className="form-actions">
              <button className="primary" disabled={busy}>Record advance</button>
              <button type="button" onClick={() => setAdvance(null)}>Cancel</button>
            </div>
          </form>
        </Modal>
      )}

      {deleting && (
        <Modal title={`Delete ${pf.number}?`} onClose={() => setDeleting(false)}>
          <p>This removes the proforma for good. It can't be undone.</p>
          <ErrorNotice message={error} />
          <div className="form-actions">
            <button className="danger" disabled={busy} onClick={remove}>Delete</button>
            <button type="button" onClick={() => setDeleting(false)}>Keep it</button>
          </div>
        </Modal>
      )}

      {cancelling !== null && (
        <Modal title={`Cancel ${pf.number}?`} onClose={() => setCancelling(null)}>
          <form onSubmit={cancel}>
            <p>It stays on file as cancelled and can't be converted to an invoice. You can reopen it as a draft later.</p>
            <label>Reason (optional)
              <textarea rows={2} maxLength={500} value={cancelling} onChange={(e) => setCancelling(e.target.value)} placeholder="For example, the customer changed the order" />
            </label>
            <ErrorNotice message={error} />
            <div className="form-actions">
              <button className="danger" disabled={busy}>Cancel proforma</button>
              <button type="button" onClick={() => setCancelling(null)}>Keep it</button>
            </div>
          </form>
        </Modal>
      )}

      {convert && (
        <Modal title={`Convert ${pf.number} to an invoice`} onClose={() => setConvert(null)}>
          <form onSubmit={saveConvert}>
            <p className="muted">This creates one invoice for {money(pf.total, cur)} with the same lines and tax{pf.quote_number || pf.order_number ? `, and links it to ${[pf.quote_number, pf.order_number].filter(Boolean).join(' and ')}` : ''}.
              {held > 0 ? ` The ${money(held, cur)} advance is applied as a payment, so the invoice is posted now.` : ''}</p>
            <div className="form-grid">
              <label>Invoice date<input required type="date" value={convert.invoice_date} onChange={(e) => setConvert({ ...convert, invoice_date: e.target.value })} /></label>
              <label>Due date<input required type="date" min={convert.invoice_date} value={convert.due_date} onChange={(e) => setConvert({ ...convert, due_date: e.target.value })} /></label>
              {foreign && (
                <label>Rate (1 {cur} in {pf.base_currency})<input type="number" min="0.00000001" step="any" placeholder="Uses the rate under Currencies if blank" value={convert.exchange_rate} onChange={(e) => setConvert({ ...convert, exchange_rate: e.target.value })} /></label>
              )}
            </div>
            {held === 0 && (
              <label className="check" style={{ marginTop: 12 }}>
                <input type="checkbox" checked={convert.send} onChange={(e) => setConvert({ ...convert, send: e.target.checked })} /> Post the invoice now (leave unticked to keep it as a draft invoice)
              </label>
            )}
            <ErrorNotice message={error} />
            <div className="form-actions">
              <button className="primary" disabled={busy}>Create invoice</button>
              <button type="button" onClick={() => setConvert(null)}>Cancel</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}
