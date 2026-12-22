import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useMemo, useRef, useState } from 'react';
import { Amount, StatusPill, shownStatus, styles } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import Attachments from '@/components/Attachments';
import BrandedDocument, { useDocumentBranding } from '@/components/BrandedDocument';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import PaymentLinkModal, { payLinkUrl } from '@/components/PaymentLinkModal';
import SalespersonSelect from '@/components/SalespersonSelect';
import Skeleton, { SkeletonText } from '@/components/Skeleton';
import TraceChain from '@/components/TraceChain';
import { toast } from '@/components/Toast';
import WriteOffForm from '@/components/WriteOffForm';
import DocumentEmail from '@/components/DocumentEmail';
import EInvoiceDownload from '@/components/EInvoiceDownload';
import { api, formatDate, money, today, queryId } from '@/lib/api';
import { rpc } from '@/lib/db';
import { qrSvgPath } from '@/lib/qr';
import useSubmit from '@/lib/useSubmit';
import docStyles from '@/styles/document.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';
import RelatedSheets from '@/components/sheets/RelatedSheets';

export default function Invoice() {
  return <AppShell><InvoiceDocument /></AppShell>;
}

function InvoiceDocument() {
  const canEdit = useAccount()?.canEdit !== false;
  const router = useRouter();
  const id = queryId(router.query.id);
  const [invoice, setInvoice] = useState<any>(null);
  const [company, setCompany] = useState('');
  const [error, setError] = useState('');
  const [refunding, setRefunding] = useState(false);
  const [writingOff, setWritingOff] = useState(false);
  const [linking, setLinking] = useState(false);
  const [dispute, setDispute] = useState<{ id: string; reference: string; status_label: string } | null>(null);
  // Buyer address and tax number, and the signed e-invoice QR when there is one (migration 870)
  const [extras, setExtras] = useState<{ customer?: { address?: string | null; tax_number?: string | null }; einvoice?: { number: string; qr: string } | null } | null>(null);
  // The customer's credit on account and whether this invoice can be paid from Receive payment (migration 871:
  // only invoices in the main currency are listed there)
  const [ar, setAr] = useState<{ credit: number; listed: boolean } | null>(null);
  const brand = useDocumentBranding();
  // India: IRN, acknowledgement and the IRP's signed QR code (migration 1025), printed when there is one
  const [gst, setGst] = useState<{ irn: string; ack_no: string; ack_date: string; qr: string; status: string; environment: string; ewb_no: string | null } | null>(null);
  const qrText = extras?.einvoice?.qr || gst?.qr || null;
  const qr = useMemo(() => { try { return qrText ? qrSvgPath(qrText) : null; } catch { return null; } }, [qrText]);

  const load = async () => {
    try {
      setInvoice(await api.get(`/api/accounting/invoices/${id}`));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    if (!id) return;
    load();
    api.get('/api/me').then((me) => setCompany(me.tenant.name)).catch((err) => setError(err.message));
    rpc<{ live: { id: string; reference: string; status_label: string } | null }>('accounting', 'invoice_dispute_badge', { p_invoice: id })
      .then((res) => setDispute(res?.live || null)).catch(() => undefined);
    rpc<any>('accounting', 'document_invoice_extras', { p_invoice: id }).then(setExtras).catch(() => setExtras(null));
    rpc<any>('einvoice', 'gst_for_invoice', { p_source: id }).then(setGst).catch(() => setGst(null));
  }, [id]);

  const customerId: string = invoice?.customer_id || '';
  const paidSoFar = invoice ? `${invoice.amount_paid}/${invoice.amount_credited}/${invoice.status}` : '';
  useEffect(() => {
    setAr(null);
    if (!customerId || !id) return;
    let live = true;
    rpc<{ credit: number; invoices: { id: string }[] }>('accounting', 'ar_customer', { p_customer: customerId })
      .then((res) => { if (live) setAr({ credit: Number(res?.credit || 0), listed: (res?.invoices || []).some((row) => row.id === id) }); })
      .catch(() => undefined);
    return () => { live = false; };
  }, [customerId, id, paidSoFar]);

  // Every unpaid invoice carries a pay-now link (page and PDF) once card payments are set up
  const autoLinked = useRef(false);
  useEffect(() => {
    if (!invoice || autoLinked.current) return;
    const owed = Number(invoice.amount) - Number(invoice.amount_paid) - Number(invoice.amount_credited);
    const hasLink = Array.isArray(invoice.payment_links) ? invoice.payment_links.length > 0 : Boolean(invoice.payment_links?.token);
    if (hasLink || owed <= 0 || !['sent', 'partial'].includes(invoice.status)) return;
    autoLinked.current = true;
    api.get('/api/accounting/online-payments')
      .then((settings) => (settings.ready && settings.account_id
        ? api.post(`/api/accounting/invoices/${invoice.id}/payment-link`, {}).then(load) : null))
      .catch(() => undefined);
  }, [invoice]);

  const { busy, run: once } = useSubmit();
  // One action at a time, so a double click cannot repeat it
  const run = (question: string, action: () => Promise<unknown>, title: string, detail?: string) => once(async () => {
    if (!(await confirmDialog(question))) return;
    try {
      await action();
      await load();
      toast.success(title, { detail });
    } catch (err: any) {
      setError(err.message);
    }
  });

  if (error && !invoice) return <ErrorNotice title="Invoice didn’t load" message={error} onRetry={load} />;
  if (!invoice) return (
    <div className="stack" role="status" aria-label="Loading invoice">
      <div className="page-head"><Skeleton width={90} height={14} /><Skeleton width={180} height={34} radius={8} /></div>
      <div className="card document">
        <div className="document-head">
          <div style={{ display: 'grid', gap: 8 }}><Skeleton width={200} height={24} /><Skeleton width={70} height={12} /></div>
          <div style={{ display: 'grid', gap: 8, justifyItems: 'end' }}><Skeleton width={110} height={14} /><Skeleton width={130} height={12} /><Skeleton width={130} height={12} /></div>
        </div>
        <SkeletonText lines={4} />
        <div style={{ display: 'grid', gap: 8, justifyItems: 'end' }}><Skeleton width={220} height={14} /><Skeleton width={220} height={20} /></div>
      </div>
    </div>
  );

  const balance = Number(invoice.amount) - Number(invoice.amount_paid) - Number(invoice.amount_credited);
  const sales = Math.round(Number(invoice.subtotal) * Number(invoice.exchange_rate) * 100) / 100;
  const payable = (invoice.status === 'sent' || invoice.status === 'partial') && balance > 0;
  // One link per invoice; the database may send it as one row or a list of one
  const linkRow = Array.isArray(invoice.payment_links) ? invoice.payment_links[0] : invoice.payment_links;
  const payUrl = linkRow?.token ? payLinkUrl(linkRow.token) : '';
  // Card payments that came in but could not be put on the invoice automatically
  const toReview = (invoice.online_payments || []).filter((row: any) => row.status === 'review');

  return (
    <div className="stack">
      <div className="page-head no-print">
        <div className="row-actions">
          <Link href="/dashboard/accounting">← Invoices</Link>
          <StatusPill status={shownStatus(invoice)} />
          {dispute && <Link href={`/dashboard/accounting/disputes?id=${dispute.id}`} className="badge pending" title={`${dispute.reference}, ${dispute.status_label}. Reminders are paused.`}>Disputed</Link>}
        </div>
        <div className="row-actions">
          {invoice.customer_id && <Link href={`/dashboard/accounting/statements?customer=${invoice.customer_id}`}>Customer statement</Link>}
          {['sent', 'partial', 'paid'].includes(invoice.status) && <DocumentEmail kind="invoice" refId={invoice.id} label="Email invoice" />}
          {['sent', 'partial', 'paid'].includes(invoice.status) && <Link className="button" href={`/dashboard/docs/sign-builder?type=invoice&id=${invoice.id}`}>Send for signature</Link>}
          {['sent', 'partial', 'paid'].includes(invoice.status) && <EInvoiceDownload kind="invoice" refId={invoice.id} />}
          {payable && ar?.listed && <Link className="button" href={`/dashboard/accounting/receive-payment?customer=${invoice.customer_id}`}>Receive payment</Link>}
          {payable && <button onClick={() => setLinking(true)}>Get payment link</button>}
          {payable && (
            <button onClick={() => setWritingOff(true)}>Write off</button>
          )}
          {Number(invoice.amount_paid) > 0 && <button onClick={() => setRefunding(true)}>Refund</button>}
          {invoice.status === 'sent' && (
            <button className="danger" disabled={busy} onClick={() => run(
              `Void ${invoice.invoice_number}? Its ledger entry will be reversed.`,
              () => api.put(`/api/accounting/invoices/${invoice.id}`, { status: 'void' }),
              `${invoice.invoice_number} voided`,
              'Its ledger entry was reversed. The customer no longer owes it.'
            )}>Void invoice</button>
          )}
          <button className="primary always" onClick={() => window.print()}>Print or save as PDF</button>
        </div>
      </div>

      <div className="no-print"><ErrorNotice message={error} onRetry={load} /></div>

      {payable && invoice.due_date < today() && (
        <div className={`card no-print ${styles.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            <li>{money(balance, invoice.currency)} is overdue since {formatDate(invoice.due_date)}. {payUrl ? 'Resend the payment link' : 'Send a payment link'} or record the payment when it arrives.{' '}
              <button type="button" className="small" onClick={() => setLinking(true)}>{payUrl ? 'Payment link' : 'Get payment link'}</button></li>
          </ul>
        </div>
      )}

      {payable && ar?.listed && ar.credit > 0 && (
        <div className="card no-print" role="note" aria-label="Credit on account">
          <p className="wrap" style={{ margin: 0 }}>
            {invoice.customer_name} has {money(ar.credit, invoice.currency)} of credit on account.{' '}
            <Link href={`/dashboard/accounting/receive-payment?tab=credit&customer=${invoice.customer_id}`}>Use it on this invoice</Link>
          </p>
        </div>
      )}

      <BrandedDocument
        kind="invoice"
        brand={brand}
        fallbackName={company}
        number={invoice.invoice_number}
        status={invoice.status === 'void' ? <StatusPill status="void" /> : undefined}
        meta={[
          ['Date', formatDate(invoice.invoice_date)],
          ['Due', formatDate(invoice.due_date)],
          ['Currency', invoice.currency],
          ['Rate', Number(invoice.exchange_rate) !== 1 ? String(Number(invoice.exchange_rate)) : null]
        ]}
        parties={[{ label: 'Bill to', lines: [
          invoice.customer_name,
          extras?.customer?.address || null,
          invoice.customer_email || null,
          extras?.customer?.tax_number ? `Tax number ${extras.customer.tax_number}` : null
        ] }]}
        extra={qr && (
          <>
            <div className={docStyles.qr}>
              <svg viewBox={`0 0 ${qr.size} ${qr.size}`} role="img" aria-label={`E-invoice QR code for ${invoice.invoice_number}`} shapeRendering="crispEdges"><path d={qr.path} fill="#000" /></svg>
            </div>
            {extras?.einvoice?.qr ? <div className="muted small">E-invoice {extras?.einvoice?.number}</div> : gst && (
              <div className="muted small">
                <div>IRN <span className="mono" style={{ wordBreak: 'break-all' }}>{gst.irn}</span></div>
                <div>Ack no. {gst.ack_no} · {gst.ack_date ? new Date(gst.ack_date).toLocaleDateString() : ''}</div>
                {gst.ewb_no && <div>E-way bill {gst.ewb_no}</div>}
                {gst.status === 'cancelled' && <div><b>IRN cancelled</b></div>}
                {gst.environment === 'sandbox' && <div>IRP sandbox (test)</div>}
              </div>
            )}
          </>
        )}
      >
        <div className="table-wrap">
          <table>
            <thead>
              <tr><th>Description</th><th className="num">Quantity</th><th className="num">Price</th><th className="num">Amount</th></tr>
            </thead>
            <tbody>
              {invoice.line_items.map((line: any, index: number) => (
                <tr key={index}>
                  <td className="wrap">{line.description}</td>
                  <td className="num">{line.quantity}</td>
                  <td className="num"><Amount value={line.unit_price} currency={invoice.currency} /></td>
                  <td className="num"><Amount value={line.quantity * line.unit_price} currency={invoice.currency} /></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>

        <div className="document-totals">
          {Number(invoice.tax_amount) > 0 && (
            <>
              <div><span>Subtotal</span><span>{money(invoice.subtotal, invoice.currency)}</span></div>
              <div><span>Tax</span><span>{money(invoice.tax_amount, invoice.currency)}</span></div>
            </>
          )}
          <div><span>Total</span><span>{money(invoice.amount, invoice.currency)}</span></div>
          {Number(invoice.amount_paid) > 0 && <div><span>Paid</span><span>{money(invoice.amount_paid, invoice.currency)}</span></div>}
          {Number(invoice.amount_credited) > 0 && <div><span>Credited</span><span>{money(invoice.amount_credited, invoice.currency)}</span></div>}
          <div className="due"><span>Balance due</span><Amount value={invoice.status === 'void' ? 0 : balance} currency={invoice.currency} strong /></div>
        </div>

        {invoice.description && <p className="wrap">{invoice.description}</p>}

        {payable && payUrl && (
          <p className="wrap"><strong>Pay online by card, bank or local methods:</strong> <a href={payUrl}>{payUrl}</a></p>
        )}
      </BrandedDocument>

      {toReview.length > 0 && (
        <div className="card no-print">
          <h2>Card payments to check</h2>
          <p className="muted">These card payments came in but could not be added to the invoice by themselves. Check them in Stripe, then record or refund them.</p>
          <ul>
            {toReview.map((row: any) => (
              <li key={row.id} className="wrap">{formatDate(row.paid_at)}: {money(row.amount, row.currency)}{row.reference ? ` (${row.reference})` : ''}. {row.note}</li>
            ))}
          </ul>
        </div>
      )}

      {Number(invoice.stock_cost) !== 0 && (
        <div className="card no-print">
          <h2>Profit</h2>
          <p className="muted">In your main currency{Number(invoice.exchange_rate) !== 1 && ', at this invoice\'s rate'}, before tax. Stock is costed at its average cost when the invoice was sent.</p>
          <div className="stats">
            <div><div className="stat-label">Sales</div><div className="stat-value">{money(sales)}</div></div>
            <div><div className="stat-label">Cost of stock</div><div className="stat-value">{money(invoice.stock_cost)}</div></div>
            <div><div className="stat-label">Gross profit</div><div className="stat-value">{money(sales - Number(invoice.stock_cost))}</div><div className="muted">{sales ? `${Math.round(((sales - Number(invoice.stock_cost)) / sales) * 100)}% margin` : ''}</div></div>
          </div>
        </div>
      )}

      {canEdit && invoice.status !== 'void' && (
        <div className="card no-print">
          <SalespersonSelect value={invoice.salesperson_id} disabled={busy} onChange={(value) => once(async () => {
            try {
              const saved = await api.put(`/api/accounting/invoices/${invoice.id}`, { salesperson_id: value || null });
              if ((saved?.salesperson_id ?? '') !== value) throw new Error('The salesperson was not saved. Try again in a few minutes.');
              await load();
              toast.success('Salesperson saved', { detail: value ? 'This invoice now counts towards their sales target.' : 'This invoice now counts towards nobody.' });
            } catch (err: any) {
              setError(err.message);
            }
          })} />
        </div>
      )}

      <div className="card no-print"><TraceChain kind="invoice" id={invoice.id} /></div>

      <div className="card no-print"><Attachments recordType="invoice" recordId={invoice.id} /></div>
      <div className="no-print"><RelatedSheets kind="invoice" id={invoice.id} name={invoice.invoice_number || 'Invoice'} /></div>

      {invoice.payments.length > 0 && (
        <div className="card table-wrap no-print">
          <h2>Payments</h2>
          <table className={styles.collapse}>
            <thead><tr><th>Date</th><th className={styles.lo}>Account</th><th className={styles.lo}>Reference</th><th className="num">Amount</th><th /></tr></thead>
            <tbody>
              {invoice.payments.map((payment: any) => (
                <tr key={payment.id}>
                  <td>{formatDate(payment.payment_date)}</td>
                  <td className={styles.lo}>{payment.account?.code} {payment.account?.name}{payment.is_write_off && <> <span className="badge">Write-off</span></>}</td>
                  <td className={`wrap ${styles.lo}`}>{payment.reference || '—'}</td>
                  <td className="num"><Amount value={payment.amount} currency={invoice.currency} dim={Boolean(payment.voided_at)} /></td>
                  <td className="num">
                    {!payment.voided_at && !payment.is_write_off && <Link className="button small" href={`/dashboard/accounting/receipt/${payment.id}`}>Receipt</Link>}{' '}
                    {payment.voided_at
                      ? <StatusPill status="void" />
                      : <button className="small danger" disabled={busy} onClick={() => run(
                          payment.is_write_off
                            ? 'Undo this write-off? Its ledger entry will be reversed and the balance will be owed again.'
                            : 'Void this payment? Its ledger entry will be reversed.',
                          () => api.post(`/api/accounting/payments/${payment.id}/void`, {}),
                          payment.is_write_off ? 'Write-off undone' : 'Payment voided',
                          `${money(payment.amount, invoice.currency)} is owed again.`
                        )}>{payment.is_write_off ? 'Undo write-off' : 'Void'}</button>}
                  </td>
                </tr>
              ))}
              {invoice.payments.length > 1 && (
                <tr className={styles.totalRow}>
                  <td>Total received</td><td className={styles.lo} /><td className={styles.lo} />
                  <td className="num"><Amount value={invoice.payments.filter((payment: any) => !payment.voided_at && !payment.is_write_off).reduce((sum: number, payment: any) => sum + Number(payment.amount), 0)} currency={invoice.currency} strong /></td>
                  <td />
                </tr>
              )}
            </tbody>
          </table>
        </div>
      )}

      {invoice.credit_notes.length > 0 && (
        <div className="card table-wrap no-print">
          <h2>Credit notes</h2>
          <table className={styles.collapse}>
            <thead><tr><th>Number</th><th>Date</th><th className={styles.lo}>Reason</th><th className="num">Amount</th><th /></tr></thead>
            <tbody>
              {invoice.credit_notes.map((credit: any) => (
                <tr key={credit.id}>
                  <td><Link href={`/dashboard/accounting/credit-note/${credit.id}`}>{credit.credit_number}</Link>{credit.refund_account_id && <> <span className="badge">Refund</span></>}</td>
                  <td>{formatDate(credit.credit_date)}</td>
                  <td className={`wrap ${styles.lo}`}>{credit.reason}</td>
                  <td className="num"><Amount value={credit.amount} currency={invoice.currency} dim={Boolean(credit.voided_at)} /></td>
                  <td className="num">
                    {!credit.voided_at && <DocumentEmail kind="credit_note" refId={credit.id} className="small" />}{' '}
                    {!credit.voided_at && <EInvoiceDownload kind="credit_note" refId={credit.id} className="small" label="E-invoice" />}{' '}
                    {credit.voided_at
                      ? <StatusPill status="void" />
                      : <button className="small danger" disabled={busy} onClick={() => run(
                          `Void ${credit.credit_number}? Its ledger entry will be reversed.`,
                          () => api.post(`/api/accounting/credit-notes/${credit.id}/void`, {}),
                          `${credit.credit_number} voided`,
                          `${money(credit.amount, invoice.currency)} is back on the invoice.`
                        )}>Void</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {writingOff && <WriteOffForm invoice={invoice} onClose={() => setWritingOff(false)} onSaved={load} />}
      {linking && <PaymentLinkModal invoice={invoice} onClose={() => setLinking(false)} onSaved={load} />}
      {refunding && <RefundForm invoice={invoice} onClose={() => setRefunding(false)} onSaved={load} />}
    </div>
  );
}

function RefundForm({ invoice, onClose, onSaved }: { invoice: any; onClose: () => void; onSaved: () => void }) {
  const paid = Number(invoice.amount_paid);
  const [accounts, setAccounts] = useState<any[]>([]);
  const [form, setForm] = useState({ amount: paid.toFixed(2), credit_date: today(), account_id: '', reason: '', exchange_rate: '' });
  const [base, setBase] = useState(invoice.currency);
  const [error, setError] = useState('');
  const set = (field: string, value: string) => setForm((current) => ({ ...current, [field]: value }));

  useEffect(() => {
    api.get('/api/accounting/accounts')
      .then((rows) => {
        const usable = rows.filter((account: any) => account.is_cash && account.is_active);
        setAccounts(usable);
        if (usable[0]) set('account_id', usable[0].id);
      })
      .catch((err) => setError(err.message));

    api.get('/api/accounting/currencies')
      .then((data) => {
        setBase(data.base);
        const latest = data.rates.find((row: any) => row.currency === invoice.currency);
        if (latest) set('exchange_rate', String(Number(latest.rate)));
      })
      .catch((err) => setError(err.message));
  }, []);

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await api.post('/api/accounting/refunds', { invoice_id: invoice.id, ...form });
        toast.success('Refund recorded', { detail: `${money(form.amount, invoice.currency)} paid back on ${invoice.invoice_number}.` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={`Refund on ${invoice.invoice_number}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">Paid so far {money(paid, invoice.currency)}</p>
        <div className="form-grid">
          <label>Amount<input required type="number" min="0.01" step="0.01" max={paid} value={form.amount} onChange={(e) => set('amount', e.target.value)} /></label>
          <label>Date<input required type="date" value={form.credit_date} onChange={(e) => set('credit_date', e.target.value)} /></label>
          <label>Paid from
            <select required value={form.account_id} onChange={(e) => set('account_id', e.target.value)}>
              {accounts.map((account) => <option key={account.id} value={account.id}>{account.code} {account.name}</option>)}
            </select>
          </label>
          {invoice.currency !== base && (
            <label>Rate today (1 {invoice.currency} in {base})
              <input required type="number" min="0.00000001" step="any" value={form.exchange_rate} onChange={(e) => set('exchange_rate', e.target.value)} />
            </label>
          )}
        </div>
        <label style={{ marginTop: 12 }}>Reason<textarea required rows={2} value={form.reason} onChange={(e) => set('reason', e.target.value)} /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} className="primary">Record refund</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
