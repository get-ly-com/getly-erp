import Link from 'next/link';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useMemo, useState } from 'react';
import { StatusPill } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import BrandedDocument, { useDocumentBranding } from '@/components/BrandedDocument';
import DocumentEmail from '@/components/DocumentEmail';
import EInvoiceDownload from '@/components/EInvoiceDownload';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonText } from '@/components/Skeleton';
import { formatDate, money, queryId } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import { qrSvgPath } from '@/lib/qr';
import docStyles from '@/styles/document.module.css';

// One credit note on the company letterhead: raised on an invoice (accounting.credit_notes) or kept on the customer's
// account (accounting.ar_receipts, kind credit). "Print or save as PDF" uses the browser's own PDF printer.

type Credit = {
  id: string; onInvoice: boolean; number: string; date: string; amount: number; tax: number; reason: string; voided: boolean; refunded: boolean;
  invoice: { id: string; number: string } | null;
  // Undefined means the main currency, which money() uses by itself
  currency?: string;
  customer: { name: string | null; address: string | null; email: string | null; tax_number: string | null };
};

const byId = async (table: string, id: string | null | undefined) =>
  (id ? (await rows<any>('accounting', table, (q) => q.eq('id', id).limit(1)))[0] || null : null);

async function loadCredit(id: string): Promise<Credit> {
  const note = await byId('credit_notes', id);
  const account = note ? null : (await rows<any>('accounting', 'ar_receipts', (q) => q.eq('id', id).eq('kind', 'credit').limit(1)))[0];
  const row = note || account;
  if (!row) throw new Error('This credit note was not found.');
  const invoice = await byId('invoices', row.invoice_id);
  const customer = await byId('customers', row.customer_id || invoice?.customer_id);
  return {
    id, onInvoice: Boolean(note), number: note ? note.credit_number : account.number, date: note ? note.credit_date : account.entry_date,
    amount: Number(row.amount), tax: Number(row.tax_amount || 0), reason: row.reason || '', voided: Boolean(row.voided_at), refunded: Boolean(note?.refund_account_id),
    invoice: invoice ? { id: invoice.id, number: invoice.invoice_number } : null,
    currency: note ? invoice?.currency : undefined,
    customer: {
      name: invoice?.customer_name || customer?.name || null, address: customer?.address || null,
      email: invoice?.customer_email || customer?.email || null, tax_number: customer?.tax_number || null
    }
  };
}

export default function CreditNotePage() {
  return <AppShell><CreditNoteDocument /></AppShell>;
}

function CreditNoteDocument() {
  const id = queryId(useRouter().query.id);
  const [credit, setCredit] = useState<Credit | null>(null);
  const [code, setCode] = useState<{ qr: string; label: string } | null>(null);
  const [error, setError] = useState('');
  const brand = useDocumentBranding();
  const qr = useMemo(() => { try { return code ? qrSvgPath(code.qr) : null; } catch { return null; } }, [code]);

  const load = useCallback(async () => {
    if (!id) return;
    try { setCredit(await loadCredit(id)); setError(''); } catch (err: any) { setError(err.message); }
  }, [id]);
  useEffect(() => { load(); }, [load]);

  // The signed e-invoice QR code, where the credit note was registered. Most have none, so a failure only leaves it out.
  useEffect(() => {
    if (!id) return;
    let live = true;
    setCode(null);
    Promise.all([
      rpc<any>('accounting', 'document_credit_note_einvoice', { p_credit: id }).catch(() => null),
      rpc<any>('einvoice', 'gst_for_invoice', { p_source: id }).catch(() => null)
    ]).then(([signed, gst]) => {
      if (!live) return;
      if (signed?.qr) setCode({ qr: signed.qr, label: `E-invoice ${signed.number}` });
      else if (gst?.qr) setCode({ qr: gst.qr, label: `IRN ${gst.irn}${gst.status === 'cancelled' ? ' (cancelled)' : ''}${gst.environment === 'sandbox' ? ' (test)' : ''}` });
    });
    return () => { live = false; };
  }, [id]);

  if (error && !credit) return <ErrorNotice title="Credit note didn’t load" message={error} onRetry={load} />;
  if (!credit) return <div className="card" role="status" aria-label="Loading credit note"><SkeletonText lines={8} /></div>;

  const live = credit.onInvoice && !credit.voided;
  return (
    <div className="stack">
      <div className="page-head no-print">
        <div className="row-actions">
          {credit.onInvoice && credit.invoice
            ? <Link href={`/dashboard/accounting/invoice/${credit.invoice.id}`}>← {credit.invoice.number}</Link>
            : <Link href="/dashboard/accounting/receive-payment?tab=receipts">← Payments and credits</Link>}
          {credit.voided && <StatusPill status="void" />}
        </div>
        <div className="row-actions">
          {live && <DocumentEmail kind="credit_note" refId={credit.id} label="Email credit note" />}
          {live && <EInvoiceDownload kind="credit_note" refId={credit.id} />}
          <button className="primary always" onClick={() => window.print()}>Print or save as PDF</button>
        </div>
      </div>

      <BrandedDocument kind="credit_note" brand={brand} number={credit.number} status={credit.voided ? <StatusPill status="void" /> : undefined}
        meta={[['Date', formatDate(credit.date)], ['Invoice', credit.invoice?.number], ['Currency', credit.currency]]}
        parties={[{ label: 'Credit to', lines: [
          credit.customer.name, credit.customer.address, credit.customer.email,
          credit.customer.tax_number ? `Tax number ${credit.customer.tax_number}` : null
        ] }]}
        extra={qr && (
          <>
            <div className={docStyles.qr}>
              <svg viewBox={`0 0 ${qr.size} ${qr.size}`} role="img" aria-label={`E-invoice QR code for ${credit.number}`} shapeRendering="crispEdges"><path d={qr.path} fill="#000" /></svg>
            </div>
            <div className="muted small" style={{ wordBreak: 'break-all' }}>{code?.label}</div>
          </>
        )}>
        {credit.reason && <p className="wrap" style={{ margin: 0 }}>{credit.reason}</p>}
        <div className="document-totals">
          {credit.tax > 0 && (
            <>
              <div><span>Subtotal</span><span>{money(credit.amount - credit.tax, credit.currency)}</span></div>
              <div><span>Tax</span><span>{money(credit.tax, credit.currency)}</span></div>
            </>
          )}
          <div className="due"><span>Total credit</span><span>{money(credit.amount, credit.currency)}</span></div>
        </div>
        <p className="muted" style={{ margin: 0 }}>
          {credit.refunded ? 'Paid back to you.' : credit.onInvoice ? `Taken off invoice ${credit.invoice?.number || ''}.` : 'Kept on your account for your next invoice.'}
        </p>
      </BrandedDocument>
    </div>
  );
}
