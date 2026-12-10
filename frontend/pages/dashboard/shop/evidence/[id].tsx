import Link from 'next/link';
import { useRouter } from 'next/router';
import { Fragment, ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { riskCounts } from '@/components/ReturnRisk';
import { PAY_METHOD, TENDER, amount, cents } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { isUuid } from '@/lib/api';
import { count } from '@/lib/format';
import { rpc } from '@/lib/db';
import e from '@/styles/evidence.module.css';

// Chargeback evidence pack: one printable page with what a card dispute reply needs (commerce.dispute_evidence,
// migration 1517). Print it, or save it as a PDF from the print dialog, and upload it to the card provider.
export default function DisputeEvidence() {
  return <AppShell><EvidenceApp /></AppShell>;
}

const when = (v: any) => (v ? new Date(v).toLocaleString() : '');
const day = (v: any) => (v ? new Date(v).toLocaleDateString() : '');
const STATUS: Record<string, string> = { new: 'New', paid: 'Paid', packed: 'Packed', shipped: 'Shipped or collected', cancelled: 'Cancelled', refunded: 'Refunded' };
const RISK: Record<string, string> = { high: 'High', medium: 'Medium', low: 'Low' };

function Block({ title, children }: { title: string; children: ReactNode }) {
  return <section className={e.block}><h2>{title}</h2>{children}</section>;
}

function Facts({ rows }: { rows: [string, ReactNode][] }) {
  const shown = rows.filter(([, v]) => v !== null && v !== undefined && v !== '' && v !== false);
  return <dl className={e.facts}>{shown.map(([k, v]) => <Fragment key={k}><dt>{k}</dt><dd>{v}</dd></Fragment>)}</dl>;
}

function EvidenceApp() {
  const router = useRouter();
  const id = typeof router.query.id === 'string' ? router.query.id : '';
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    if (!id) return;
    if (!isUuid(id)) { setError('This link is not a valid order.'); return; }
    try { setData(await rpc('commerce', 'dispute_evidence', { p_order: id })); setError(''); } catch (err: any) { setError(err.message); }
  }, [id]);
  useEffect(() => { load(); }, [load]);

  useEffect(() => {
    if (data?.order) document.title = `Dispute evidence, order #${data.order.number}`;
  }, [data]);

  if (error) return <div className="stack"><ErrorNotice title="The evidence pack didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" role="status" aria-label="Loading the evidence pack"><SkeletonTable rows={8} columns={3} /></div>;

  const o = data.order;
  const cur = o.currency;
  const c = data.customer || {};
  const a = data.address || {};
  const prev = data.previous_orders || {};
  const risk = data.risk;
  const pickup = data.pickup;
  const addr = [a.line1, a.line2, a.city, a.postcode, a.country].filter(Boolean).join(', ');
  const delivered = (data.shipments || []).find((x: any) => x.delivered_at);

  return (
    <div className={e.sheet}>
      <div className={`${e.toolbar} no-print`}>
        <Link href={`/dashboard/shop/orders?id=${o.id}`} className="button">Back to the order</Link>
        <button type="button" className="primary" onClick={() => window.print()}>Print or save as PDF</button>
      </div>

      <header className={e.head}>
        <div>
          <h1>Dispute evidence: order #{o.number}</h1>
          <p className="muted">{data.shop?.name}{data.shop?.email ? ` · ${data.shop.email}` : ''}</p>
        </div>
        <div style={{ textAlign: 'right' }}>
          <p><strong>{amount(cents(Number(o.total) - Number(o.points_value || 0)), cur)}</strong></p>
          <p className="muted small">Prepared {when(data.generated_at)}</p>
        </div>
      </header>

      <Block title="Summary">
        <div className={e.grid}>
          <Facts rows={[
            ['Order number', `#${o.number}`],
            ['Invoice number', data.invoice?.number || 'Not found in Accounting'],
            ['Invoice date', day(data.invoice?.date)],
            ['Ordered', when(o.created_at)],
            ['Where', o.channel === 'pos' ? 'In store, at the register' : 'Online shop'],
            ['Status', STATUS[o.status] || o.status]
          ]} />
          <Facts rows={[
            ['Paid', o.paid_at ? `${when(o.paid_at)}, ${amount(o.paid_amount, cur)}` : 'Not paid'],
            ['Packed', when(o.packed_at)],
            [data.fulfilment === 'pickup' ? 'Collected' : 'Shipped', when(o.shipped_at)],
            ['Delivered', delivered ? when(delivered.delivered_at) : ''],
            ['Tracking', o.tracking],
            ['Refunded', Number(o.refunded) > 0 ? amount(o.refunded, cur) : '']
          ]} />
        </div>
      </Block>

      <Block title="Customer">
        <div className={e.grid}>
          <Facts rows={[['Name', c.name], ['Email', c.email], ['Phone', c.phone]]} />
          <Facts rows={[
            ['Earlier orders', `${count(prev.count)}${prev.count ? ` (${count(prev.paid)} paid, ${count(prev.delivered_or_collected)} shipped or collected, ${count(prev.refunded)} with a refund)` : ''}`],
            ['First order', day(prev.first_at)],
            ['Refund history', risk ? `${RISK[risk.level] || risk.level} return risk: ${riskCounts(risk)}` : '']
          ]} />
        </div>
      </Block>

      <Block title={data.fulfilment === 'pickup' ? 'Pickup' : data.fulfilment === 'in_store' ? 'Sold in store' : 'Delivery'}>
        {data.fulfilment === 'pickup' ? (
          <Facts rows={[
            ['Collected from', pickup?.store || 'The shop'],
            ['Slot', pickup?.slot_start ? `${when(pickup.slot_start)}${pickup.slot_end ? ` to ${when(pickup.slot_end)}` : ''}` : ''],
            ['Ready', when(pickup?.ready_at)],
            ['Shopper told', when(pickup?.message_sent_at)],
            ['Collected', pickup?.collected_at ? `${when(pickup.collected_at)}${pickup.collected_name ? `, by ${pickup.collected_name}` : ''}` : ''],
            ['Pickup status', pickup?.status],
            ['Closed', pickup?.closed_reason]
          ]} />
        ) : data.fulfilment === 'in_store' ? (
          <p className={e.none}>The customer bought this at the register and took the goods with them.</p>
        ) : (
          <Facts rows={[['Ship to', addr || 'No address given'], ['Delivery method', o.shipping_method], ['Tracking', o.tracking]]} />
        )}
        {(data.shipments || []).length > 0 && (
          <div className="table-wrap" style={{ marginTop: 8 }}><table className={e.table}>
            <thead><tr><th>Courier</th><th>Air waybill</th><th>Booked</th><th>Delivered</th><th>Status</th></tr></thead>
            <tbody>{data.shipments.map((x: any, n: number) => (
              <tr key={n}><td>{x.courier || 'Courier'}</td><td>{x.awb}</td><td>{when(x.booked_at)}</td><td>{when(x.delivered_at) || '—'}</td><td>{x.status}{Number(x.cod_amount) > 0 ? `, ${amount(x.cod_amount, cur)} cash on delivery` : ''}</td></tr>
            ))}</tbody>
          </table></div>
        )}
        {pickup?.events?.length > 0 && (
          <div className="table-wrap" style={{ marginTop: 8 }}><table className={e.table}>
            <thead><tr><th>When</th><th>Pickup step</th><th>Detail</th></tr></thead>
            <tbody>{pickup.events.map((x: any, n: number) => <tr key={n}><td>{when(x.at)}</td><td>{String(x.kind).replace(/_/g, ' ')}</td><td>{x.detail}</td></tr>)}</tbody>
          </table></div>
        )}
      </Block>

      <Block title="Items">
        {(data.lines || []).length === 0 ? <p className={e.none}>No item lines found on this order.</p> : <div className="table-wrap"><table className={e.table}>
          <thead><tr><th>Item</th><th>SKU</th><th className={e.n}>Qty</th><th className={e.n}>Price</th><th className={e.n}>Total</th></tr></thead>
          <tbody>{(data.lines || []).map((l: any, n: number) => (
            <tr key={n}><td>{l.name}{l.returned > 0 ? ` (${count(l.returned)} returned)` : ''}</td><td>{l.sku || '—'}</td><td className={e.n}>{Number(l.quantity || 0).toLocaleString()}</td><td className={e.n}>{amount(l.unit_price, cur)}</td><td className={e.n}>{amount(l.net, cur)}</td></tr>
          ))}</tbody>
        </table></div>}
        <div className={e.totals}>
          <div><span>Subtotal</span><span>{amount(o.subtotal, cur)}</span></div>
          {Number(o.discount) > 0 && <div><span>Discount{o.discount_code ? ` (${o.discount_code})` : ''}</span><span>−{amount(o.discount, cur)}</span></div>}
          {Number(o.shipping) > 0 && <div><span>Shipping</span><span>{amount(o.shipping, cur)}</span></div>}
          <div><span>Tax</span><span>{amount(o.tax, cur)}</span></div>
          {Number(o.points_value) > 0 && <div><span>Points used</span><span>−{amount(o.points_value, cur)}</span></div>}
          <div className={e.grand}><span>Total</span><span>{amount(cents(Number(o.total) - Number(o.points_value || 0)), cur)}</span></div>
          {Number(o.refunded) > 0 && <div><span>Refunded</span><span>−{amount(o.refunded, cur)}</span></div>}
        </div>
      </Block>

      <Block title="Payment">
        <Facts rows={[['Payment method', PAY_METHOD[o.payment_method] || o.payment_method]]} />
        {(data.card_payments || []).length > 0 && (
          <div className="table-wrap" style={{ marginTop: 8 }}><table className={e.table}>
            <thead><tr><th>Card payment</th><th>Our reference</th><th>Provider reference</th><th>Status</th><th className={e.n}>Amount</th></tr></thead>
            <tbody>{data.card_payments.map((p: any, n: number) => (
              <tr key={n}><td>{p.provider}{p.mode && p.mode !== 'live' ? ` (${p.mode})` : ''}<div className="muted small">{when(p.at)}</div></td><td>{p.reference}</td><td>{p.provider_ref || '—'}</td><td>{p.status}{p.detail ? `: ${p.detail}` : ''}</td><td className={e.n}>{amount(p.amount, p.currency)}</td></tr>
            ))}</tbody>
          </table></div>
        )}
        {(data.payments || []).length > 0 ? (
          <div className="table-wrap" style={{ marginTop: 8 }}><table className={e.table}>
            <thead><tr><th>Payment received</th><th>Reference</th><th>When</th><th className={e.n}>Amount</th></tr></thead>
            <tbody>{data.payments.map((p: any, n: number) => (
              <tr key={n}><td>{TENDER[p.method] || p.method}</td><td>{p.reference || '—'}</td><td>{when(p.at)}</td><td className={e.n}>{amount(p.amount, cur)}</td></tr>
            ))}</tbody>
          </table></div>
        ) : <p className={e.none} style={{ marginTop: 6 }}>No payment recorded on this order.</p>}
      </Block>

      {((data.refunds || []).length > 0 || (data.return_requests || []).length > 0) && (
        <Block title="Refunds and returns">
          {(data.refunds || []).length > 0 && (
            <div className="table-wrap"><table className={e.table}>
              <thead><tr><th>Refund</th><th>Reason</th><th>When</th><th className={e.n}>Amount</th></tr></thead>
              <tbody>{data.refunds.map((r: any, n: number) => (
                <tr key={n}><td>{TENDER[r.method] || r.method}{r.restocked ? ', items back in stock' : ''}</td><td>{r.reason}</td><td>{when(r.at)}</td><td className={e.n}>{amount(r.amount, cur)}</td></tr>
              ))}</tbody>
            </table></div>
          )}
          {(data.return_requests || []).length > 0 && (
            <div className="table-wrap" style={{ marginTop: 8 }}><table className={e.table}>
              <thead><tr><th>Return request</th><th>Reason</th><th>How</th><th>Status</th><th>When</th></tr></thead>
              <tbody>{data.return_requests.map((r: any, n: number) => (
                <tr key={n}><td>{r.code}</td><td>{r.reason}{r.note ? ` (${r.note})` : ''}</td><td>{r.how === 'store' ? 'At the shop' : 'By post'}</td><td>{r.status}</td><td>{when(r.at)}</td></tr>
              ))}</tbody>
            </table></div>
          )}
        </Block>
      )}

      <Block title="Messages and notes">
        {o.note && <Facts rows={[['Order note', o.note]]} />}
        {o.cancel_reason && <Facts rows={[['Cancel reason', o.cancel_reason]]} />}
        {(data.emails || []).length > 0 ? (
          <div className="table-wrap" style={{ marginTop: 8 }}><table className={e.table}>
            <thead><tr><th>Email to the customer</th><th>Sent to</th><th>Status</th><th>When</th></tr></thead>
            <tbody>{data.emails.map((m: any, n: number) => (
              <tr key={n}><td>{String(m.kind).replace(/_/g, ' ')}</td><td>{m.to}</td><td>{m.status}</td><td>{when(m.at)}</td></tr>
            ))}</tbody>
          </table></div>
        ) : !o.note && <p className={e.none}>No notes or emails on this order.</p>}
      </Block>

      <p className={e.foot}>
        Taken from {data.shop?.company || data.shop?.name}’s records on {when(data.generated_at)}. Add courier proof of delivery, photos or chat screenshots you hold when you send this to the card provider.
      </p>
    </div>
  );
}
