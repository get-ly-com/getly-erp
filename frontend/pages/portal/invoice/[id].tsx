import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import BrandedDocument, { Branding } from '@/components/BrandedDocument';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { dayText, moneyText } from '@/lib/marketing';
import { qrSvgPath } from '@/lib/qr';
import docStyles from '@/styles/document.module.css';
import p from '@/styles/portal.module.css';

// A customer's invoice on the company's letterhead, laid out for printing. "Download PDF" uses the browser's own
// print-to-PDF, so the file matches what is on screen.

type Line = { description?: string; name?: string; quantity?: number; qty?: number; unit_price?: number; price?: number; amount?: number; total?: number };
type Invoice = {
  id: string; number: string; date: string; due: string | null; status: string; description: string | null; lines: Line[];
  subtotal: number; tax: number; amount: number; paid: number; balance: number; currency: string;
  customer: { name: string; email: string | null; address: string | null; tax_number?: string | null };
  company: string; company_address: string | null; pay_url: string | null;
  branding?: Branding | null; einvoice?: { number: string; qr: string } | null;
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export default function PortalInvoice() {
  const router = useRouter();
  const id = typeof router.query.id === 'string' ? router.query.id : '';
  const [invoice, setInvoice] = useState<Invoice | null>(null);
  const [error, setError] = useState('');
  const [signedOut, setSignedOut] = useState(false);
  const qr = useMemo(() => { try { return invoice?.einvoice?.qr ? qrSvgPath(invoice.einvoice.qr) : null; } catch { return null; } }, [invoice?.einvoice?.qr]);

  useEffect(() => {
    if (!router.isReady) return;
    if (!UUID.test(id)) { setError('Invoice not found'); return; }
    fetch(`/api/portal/data?what=invoice&id=${id}`, { cache: 'no-store' }).then(async (response) => {
      const result = await response.json().catch(() => null);
      if (response.status === 401) return setSignedOut(true);
      if (!response.ok) return setError(result?.error || 'Something went wrong. Please try again.');
      setInvoice(result);
    }).catch(() => setError('Something went wrong. Please try again.'));
  }, [router.isReady, id]);

  if (signedOut) return <div className={p.invoice}><div className="card"><EmptyState icon="info" title="You’re signed out" action={{ label: 'Back to the portal', href: '/portal' }} /></div></div>;
  if (error) return <div className={p.invoice}><div className="card"><EmptyState icon="invoice" title={error} action={{ label: 'Back to the portal', href: '/portal/home' }} /></div></div>;

  const qty = (l: Line) => Number(l.quantity ?? l.qty ?? 1);
  const price = (l: Line) => Number(l.unit_price ?? l.price ?? (l.amount ?? l.total ?? 0) / (qty(l) || 1));
  const total = (l: Line) => Number(l.amount ?? l.total ?? qty(l) * price(l));

  return (
    <div className={p.shell}>
      <Head><title>{invoice ? `Invoice ${invoice.number} | ${invoice.company}` : 'Invoice'}</title><meta name="robots" content="noindex" /></Head>
      <div className={p.invoice}>
        <div className={p.printBar}>
          <Link href="/portal/home" className="button ghost">Back</Link>
          {invoice?.pay_url && <a className="button primary" href={invoice.pay_url}>Pay {moneyText(invoice.balance, invoice.currency)}</a>}
          <button onClick={() => window.print()} disabled={!invoice}><Icon name="docs" size={14} /> Download PDF</button>
        </div>
        {!invoice ? <Skeleton height={640} radius={16} /> : (
          // The company's own letterhead (logo, legal name, tax number, bank details, terms), migrations 870 and 901
          <BrandedDocument
            kind="invoice"
            brand={invoice.branding || null}
            fallbackName={invoice.company}
            number={invoice.number}
            meta={[
              ['Date', dayText(invoice.date)],
              ['Due', invoice.due ? dayText(invoice.due) : null],
              ['Status', invoice.status === 'paid' ? 'Paid' : invoice.status === 'partial' ? 'Part paid' : 'Open'],
              ['Currency', invoice.currency]
            ]}
            parties={[{ label: 'Bill to', lines: [
              invoice.customer.name,
              invoice.customer.address || null,
              invoice.customer.email || null,
              invoice.customer.tax_number ? `Tax number ${invoice.customer.tax_number}` : null
            ] }]}
            extra={qr && (
              <>
                <div className={docStyles.qr}>
                  <svg viewBox={`0 0 ${qr.size} ${qr.size}`} role="img" aria-label={`E-invoice QR code for ${invoice.number}`} shapeRendering="crispEdges"><path d={qr.path} fill="#000" /></svg>
                </div>
                <div className="muted small">E-invoice {invoice.einvoice?.number}</div>
              </>
            )}
          >
            {invoice.description && <p className="wrap" style={{ margin: 0 }}>{invoice.description}</p>}
            <div className="table-wrap"><table>
              <thead><tr><th>Item</th><th className="num">Qty</th><th className="num">Price</th><th className="num">Amount</th></tr></thead>
              <tbody>{invoice.lines.length === 0
                ? <tr><td colSpan={4}>{invoice.description || 'Services'}</td></tr>
                : invoice.lines.map((l, i) => <tr key={i}><td className="wrap">{l.description || l.name || 'Item'}</td><td className="num">{qty(l)}</td><td className="num">{moneyText(price(l), invoice.currency)}</td><td className="num">{moneyText(total(l), invoice.currency)}</td></tr>)}
              </tbody>
            </table></div>
            <div className="document-totals">
              <div><span>Subtotal</span><span>{moneyText(invoice.subtotal, invoice.currency)}</span></div>
              {Number(invoice.tax) > 0 && <div><span>Tax</span><span>{moneyText(invoice.tax, invoice.currency)}</span></div>}
              <div><span>Total</span><span>{moneyText(invoice.amount, invoice.currency)}</span></div>
              {Number(invoice.paid) > 0 && <div><span>Paid</span><span>{moneyText(invoice.paid, invoice.currency)}</span></div>}
              <div className="due"><span>Left to pay</span><span>{moneyText(invoice.balance, invoice.currency)}</span></div>
            </div>          </BrandedDocument>
        )}
      </div>
    </div>
  );
}
