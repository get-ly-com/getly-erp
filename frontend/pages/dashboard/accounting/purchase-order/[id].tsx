import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { StatusPill } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import BrandedDocument, { useDocumentBranding } from '@/components/BrandedDocument';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonText } from '@/components/Skeleton';
import { formatDate, money, queryId } from '@/lib/api';
import { rpc } from '@/lib/db';

// A purchase order as the supplier sees it, on the company letterhead (accounting.document_purchase_order, migration 870).
// "Print or save as PDF" uses the browser's own PDF printer.

type Order = {
  id: string; number: string; status: string; order_date: string; expected_date: string | null; currency: string;
  notes: string | null; total: number; subtotal: number; tax: number; approved: boolean; approved_at: string | null;
  supplier_promised_date: string | null;
  vendor: { name?: string; email?: string | null; phone?: string | null; address?: string | null; tax_number?: string | null };
  lines: { description: string | null; quantity: number; unit_price: number; amount: number; tax: string | null }[];
};

export default function PurchaseOrderPrint() {
  return <AppShell><OrderDocument /></AppShell>;
}

function OrderDocument() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const brand = useDocumentBranding();
  const [order, setOrder] = useState<Order | null>(null);
  const [error, setError] = useState('');

  const load = () => rpc<Order>('accounting', 'document_purchase_order', { p_po: id })
    .then((row) => { setOrder(row); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { if (id) load(); }, [id]);

  if (error) return <div className="stack"><ErrorNotice title="The purchase order didn’t load" message={error} onRetry={() => { load(); }} /></div>;
  if (router.isReady && !id) return <div className="stack"><div className="card"><EmptyState icon="quote" title="No purchase order chosen" line="Open one from the purchase orders list." action={{ label: 'Go to purchase orders', href: '/dashboard/accounting/purchase-orders' }} /></div></div>;
  if (!order) return <div className="stack"><div className="card"><SkeletonText lines={8} /></div></div>;

  const cur = order.currency;
  const v = order.vendor || {};
  const draft = !order.approved && order.status !== 'cancelled';

  return (
    <div className="stack">
      <div className="page-head no-print">
        <div>
          <p className="muted"><Link href="/dashboard/accounting/purchase-orders">← Purchase orders</Link></p>
          <h1>{order.number} <StatusPill status={order.status} /></h1>
        </div>
        <div className="row-actions">
          <button className="primary always" onClick={() => window.print()}>Print or save as PDF</button>
        </div>
      </div>

      {draft && <p className="muted no-print">This order is not approved yet, so it prints marked as a draft.</p>}

      <BrandedDocument kind="purchase_order" brand={brand} number={order.number}
        status={order.status === 'cancelled' ? <StatusPill status="cancelled" /> : draft ? <span className="badge pending">Draft</span> : undefined}
        meta={[
          ['Order date', formatDate(order.order_date)],
          ['Deliver by', order.expected_date ? formatDate(order.expected_date) : null],
          ['Supplier promised', order.supplier_promised_date ? formatDate(order.supplier_promised_date) : null],
          ['Approved', order.approved_at ? formatDate(order.approved_at) : null],
          ['Currency', cur]
        ]}
        parties={[
          { label: 'Supplier', lines: [v.name || '—', v.address || null, v.email || null, v.phone || null, v.tax_number ? `Tax number ${v.tax_number}` : null] },
          ...(brand?.address ? [{ label: 'Deliver to', lines: [brand.legal_name, brand.address] }] : [])
        ]}>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Description</th><th className="num">Quantity</th><th className="num">Price</th><th>Tax</th><th className="num">Amount</th></tr></thead>
            <tbody>
              {order.lines.length === 0 && <tr><td colSpan={5} className="muted">No line detail on this order.</td></tr>}
              {order.lines.map((line, n) => (
                <tr key={n}>
                  <td className="wrap">{line.description}</td>
                  <td className="num">{Number(line.quantity)}</td>
                  <td className="num">{money(line.unit_price, cur)}</td>
                  <td>{line.tax || '—'}</td>
                  <td className="num">{money(line.amount, cur)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>

        <div className="document-totals">
          {Number(order.tax) > 0 && (
            <>
              <div><span>Subtotal</span><span>{money(order.subtotal, cur)}</span></div>
              <div><span>Tax</span><span>{money(order.tax, cur)}</span></div>
            </>
          )}
          <div className="due"><span>Order total</span><span>{money(order.total, cur)}</span></div>
        </div>

        {order.notes && <p className="wrap">{order.notes}</p>}
        <p className="muted">Please quote {order.number} on your delivery note and invoice.</p>
      </BrandedDocument>
    </div>
  );
}
