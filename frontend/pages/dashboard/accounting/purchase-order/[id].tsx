import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { StatusPill } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import BrandedDocument, { useDocumentBranding } from '@/components/BrandedDocument';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonText } from '@/components/Skeleton';
import { formatDate, money, queryId } from '@/lib/api';
import { loadApproval, type ApprovalState } from '@/components/purchasing/OrderPanel';
import SupplierEmail from '@/components/purchasing/SupplierEmail';
import { rpc } from '@/lib/db';

// A purchase order as the supplier sees it, on the company letterhead (accounting.document_purchase_order, migration 870).
// "Print or save as PDF" uses the browser's own PDF printer.

type Order = {
  id: string; number: string; status: string; order_date: string; expected_date: string | null; currency: string;
  notes: string | null; total: number; subtotal: number; tax: number; approved: boolean; approved_at: string | null;
  supplier_promised_date: string | null;
  shipping?: number; discount?: number; ship_to?: string | null; payment_terms?: string | null; incoterm?: string | null; incoterm_place?: string | null; terms?: string | null;
  vendor: { name?: string; email?: string | null; phone?: string | null; address?: string | null; tax_number?: string | null };
  lines: { description: string | null; quantity: number; unit_price: number; amount: number; tax: string | null; list_price?: number | null; discount_pct?: number | null; shipping?: boolean }[];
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
  const [approval, setApproval] = useState<ApprovalState | null>(null);
  const [emailing, setEmailing] = useState(false);
  const canEdit = useAccount()?.canEdit;

  const load = () => rpc<Order>('accounting', 'document_purchase_order', { p_po: id })
    .then((row) => { setOrder(row); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { if (id) { load(); loadApproval(id).then(setApproval).catch(() => setApproval(null)); } }, [id]);

  if (error) return <div className="stack"><ErrorNotice title="The purchase order didn’t load" message={error} onRetry={() => { load(); }} /></div>;
  if (router.isReady && !id) return <div className="stack"><div className="card"><EmptyState icon="quote" title="No purchase order chosen" line="Open one from the purchase orders list." action={{ label: 'Go to purchase orders', href: '/dashboard/accounting/purchase-orders' }} /></div></div>;
  if (!order) return <div className="stack"><div className="card"><SkeletonText lines={8} /></div></div>;

  const cur = order.currency;
  const v = order.vendor || {};
  const goods = order.lines.filter((line) => !line.shipping);
  const discounted = goods.some((line) => line.discount_pct);
  const shipping = Number(order.shipping || 0);
  const discount = Number(order.discount || 0);
  const shipTo = order.ship_to ? [order.ship_to] : brand?.address ? [brand.legal_name, brand.address] : null;
  const signed = order.approved ? (approval?.approvals || []).filter((a) => a.approved && a.signature) : [];
  const draft = !order.approved && order.status !== 'cancelled';

  return (
    <div className="stack">
      <div className="page-head no-print">
        <div>
          <p className="muted"><Link href="/dashboard/accounting/purchase-orders">← Purchase orders</Link></p>
          <h1>{order.number} <StatusPill status={order.status} /></h1>
        </div>
        <div className="row-actions">
          {approval && order.approved && canEdit && <button type="button" onClick={() => setEmailing(true)}>Email supplier</button>}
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
          ['Payment terms', order.payment_terms || null],
          ['Delivery terms', [order.incoterm, order.incoterm_place].filter(Boolean).join(' ') || null],
          ['Currency', cur]
        ]}
        parties={[
          { label: 'Supplier', lines: [v.name || '—', v.address || null, v.email || null, v.phone || null, v.tax_number ? `Tax number ${v.tax_number}` : null] },
          ...(shipTo ? [{ label: 'Deliver to', lines: shipTo }] : [])
        ]}>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Description</th><th className="num">Quantity</th><th className="num">Price</th>{discounted && <th className="num">Discount</th>}<th>Tax</th><th className="num">Amount</th></tr></thead>
            <tbody>
              {goods.length === 0 && <tr><td colSpan={discounted ? 6 : 5} className="muted">No line detail on this order.</td></tr>}
              {goods.map((line, n) => (
                <tr key={n}>
                  <td className="wrap">{line.description}</td>
                  <td className="num">{Number(line.quantity)}</td>
                  <td className="num">{money(line.list_price ?? line.unit_price, cur)}</td>
                  {discounted && <td className="num">{line.discount_pct ? `${Number(line.discount_pct)}%` : '—'}</td>}
                  <td>{line.tax || '—'}</td>
                  <td className="num">{money(line.amount, cur)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>

        <div className="document-totals">
          {(Number(order.tax) > 0 || shipping > 0 || discount > 0) && <div><span>Subtotal</span><span>{money(Number(order.subtotal) - shipping + discount, cur)}</span></div>}
          {discount > 0 && <div><span>Discount</span><span>-{money(discount, cur)}</span></div>}
          {shipping > 0 && <div><span>Shipping</span><span>{money(shipping, cur)}</span></div>}
          {Number(order.tax) > 0 && <div><span>Tax</span><span>{money(order.tax, cur)}</span></div>}
          <div className="due"><span>Order total</span><span>{money(order.total, cur)}</span></div>
        </div>

        {order.notes && <p className="wrap">{order.notes}</p>}
        {order.terms && <section><h3>Terms and conditions</h3><p className="wrap" style={{ whiteSpace: 'pre-line' }}>{order.terms}</p></section>}
        {signed.map((a) => (
          <div key={a.at} style={{ marginTop: 12 }}>
            <img src={a.signature || ''} alt={`Signature of ${a.name}`} style={{ display: 'block', maxHeight: 60, maxWidth: 220 }} />
            <span className="small">Approved by {a.name}, {formatDate(a.at)}</span>
          </div>
        ))}
        <p className="muted">Please quote {order.number} on your delivery note and invoice.</p>
      </BrandedDocument>
      {emailing && <SupplierEmail kind="purchase_order" refId={order.id} title={`Email ${order.number}`} onClose={() => setEmailing(false)} />}
    </div>
  );
}
