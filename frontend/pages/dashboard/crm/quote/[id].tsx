import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import BrandedDocument, { useDocumentBranding } from '@/components/BrandedDocument';
import Attachments from '@/components/Attachments';
import { SkeletonTable, SkeletonText } from '@/components/Skeleton';
import ErrorNotice from '@/components/ErrorNotice';
import CrmNav from '@/components/CrmNav';
import DocumentEmail from '@/components/DocumentEmail';
import QuoteForm from '@/components/QuoteForm';
import QuotePricing from '@/components/QuotePricing';
import QuoteMargin from '@/components/QuoteMargin';
import QuoteSubscription from '@/components/QuoteSubscription';
import { api, formatDate, money, queryId } from '@/lib/api';
import { documentLines } from '@/lib/documentLines';
import { quoteBadge, quoteLabel } from '../quotes';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';
import RelatedSheets from '@/components/sheets/RelatedSheets';

export default function Quote() {
  return <AppShell><QuoteApp /></AppShell>;
}

function QuoteApp() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const [quote, setQuote] = useState<any>(null);
  const [invoice, setInvoice] = useState<any>(null);
  const [company, setCompany] = useState('');
  const [error, setError] = useState('');
  const [editing, setEditing] = useState(false);
  const brand = useDocumentBranding();

  const load = async () => {
    try {
      const [row, me] = await Promise.all([api.get(`/api/crm/quotes/${id}`), api.get('/api/me')]);
      const linked = row.invoice_id ? await api.get(`/api/accounting/invoices/${row.invoice_id}`) : null;
      setQuote(row);
      setInvoice(linked);
      setCompany(me.tenant.name);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    if (id) load();
  }, [id]);

  const { busy, run: once } = useSubmit();
  // One action at a time, so a double click cannot repeat it
  const run = (action: () => Promise<unknown>) => once(async () => {
    try {
      await action();
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const setStatus = (status: string) => run(() => api.post(`/api/crm/quotes/${id}/status`, { status }));

  const accept = async () => {
    const question = `Accept ${quote.quote_number}? ${quote.deal ? 'Its deal is marked won and a' : 'A'} draft invoice is created in Accounting.`;
    if ((await confirmDialog(question))) run(() => api.post(`/api/crm/quotes/${id}/accept`, {}));
  };

  const remove = () => once(async () => {
    if (!(await confirmDialog(`Delete ${quote.quote_number}? This can't be undone.`))) return;
    try {
      await api.delete(`/api/crm/quotes/${id}`);
      router.push('/dashboard/crm/quotes');
    } catch (err: any) {
      setError(err.message);
    }
  });

  const lines = documentLines(quote?.line_items);
  const label = quote ? quoteLabel(quote) : '';

  return (
    <div className="stack">
      <div className="no-print"><CrmNav /></div>
      <div className="no-print"><ErrorNotice message={error} onRetry={() => load()} /></div>
      {!quote && !error && <div className="no-print" aria-busy="true"><SkeletonText lines={2} /><SkeletonTable rows={4} columns={5} /></div>}
      {quote && (
        <>
          <div className="page-head no-print">
            <div>
              <h1>{quote.quote_number} <span className={`badge ${quoteBadge(label)}`}>{label}</span></h1>
              {quote.deal && <p className="muted">Deal: <Link href={`/dashboard/crm/deal/${quote.deal.id}`}>{quote.deal.title}</Link></p>}
            </div>
            <div className="row-actions">
              {quote.status === 'draft' && (
                <>
                  <button className="primary" onClick={() => setStatus('sent')}>Mark sent</button>
                  <button onClick={() => setEditing(true)}>Edit</button>
                  <button disabled={busy} className="danger" onClick={remove}>Delete</button>
                </>
              )}
              {quote.status === 'sent' && (
                <>
                  <button className="primary" onClick={accept}>Accept</button>
                  <button onClick={() => setStatus('declined')}>Decline</button>
                  <Link className="button" href={`/dashboard/docs/sign-builder?type=quote&id=${quote.id}`}>Send for signature</Link>
                </>
              )}
              {['sent', 'declined'].includes(quote.status) && <button onClick={() => setStatus('draft')}>Back to draft</button>}
              {['draft', 'sent', 'accepted'].includes(quote.status) && <DocumentEmail kind="quote" refId={quote.id} label="Email quote" onSent={load} />}
              <button className="primary always" onClick={() => window.print()}>Print or save as PDF</button>
            </div>
          </div>

          {quote.status === 'accepted' && (
            <div className="card no-print">
              {invoice && invoice.status !== 'void' ? (
                <p>
                  Invoice <Link href={`/dashboard/accounting/invoice/${invoice.id}`}>{invoice.invoice_number}</Link> is <span className={`badge ${invoice.status}`}>{invoice.status}</span>
                  {invoice.status === 'draft' && ' Stock leaves when Accounting marks it sent.'}
                </p>
              ) : (
                <>
                  <p>{invoice ? `Invoice ${invoice.invoice_number} was voided.` : 'The draft invoice was deleted.'}</p>
                  <button className="primary" onClick={() => run(() => api.post(`/api/crm/quotes/${id}/invoice`, {}))}>Create invoice again</button>
                </>
              )}
            </div>
          )}

          <QuoteSubscription quoteId={quote.id} status={quote.status} />
          <QuotePricing quote={quote} onChanged={load} />
          {/* Our cost and profit: never on the customer's copy */}
          <div className="no-print"><QuoteMargin key={quote.updated_at} quoteId={quote.id} /></div>

          <BrandedDocument kind="quote" brand={brand} fallbackName={company} number={quote.quote_number}
            meta={[['Date', formatDate(quote.issue_date)], ['Valid until', quote.valid_until ? formatDate(quote.valid_until) : null]]}
            parties={[{ label: 'For', lines: [quote.company?.name, quote.contact?.name, quote.contact?.email] }]}
            preparedFor={quote.company?.name || quote.contact?.name} coverDetails={`${quote.quote_number}  ·  ${formatDate(quote.issue_date)}`}>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Description</th><th className="num">Quantity</th><th className="num">Price</th><th className="num">Discount</th><th className="num">Amount</th></tr></thead>
                <tbody>
                  {lines.length === 0 && <tr><td colSpan={5} className="muted">This quote has no lines.</td></tr>}
                  {lines.map((line: any, index: number) => (
                    <tr key={index}>
                      <td className="wrap">{line.description}</td>
                      <td className="num">{Number(line.quantity)}</td>
                      <td className="num">{money(line.unit_price)}</td>
                      <td className="num">{Number(line.discount) ? `${Number(line.discount)}%` : '—'}</td>
                      <td className="num">{money(line.net)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>

            <div className="document-totals">
              <div><span>Subtotal</span><span>{money(quote.subtotal)}</span></div>
              <div><span>Tax</span><span>{money(quote.tax_amount)}</span></div>
              <div className="due"><span>Total</span><span>{money(quote.total)}</span></div>
            </div>

            <p className="muted">Payment due {quote.due_days} days after invoice.</p>
            {quote.notes && <p className="wrap">{quote.notes}</p>}
          </BrandedDocument>

          <div className="card no-print"><Attachments recordType="quote" recordId={quote.id} /></div>
          <div className="no-print"><RelatedSheets kind="proposal" id={quote.id} name={quote.quote_number || 'Quote'} /></div>

          {editing && <QuoteForm initial={{ ...quote, valid_until: quote.valid_until || '', deal_id: quote.deal_id || '', contact_id: quote.contact_id || '', company_id: quote.company_id || '' }} onClose={() => setEditing(false)} onSaved={load} />}
        </>
      )}
    </div>
  );
}
