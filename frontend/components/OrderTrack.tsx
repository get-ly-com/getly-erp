import Link from 'next/link';
import Icon from '@/components/Icon';
import { slotLabel } from '@/components/ClickCollectPicker';
import { amount } from '@/components/ShopNav';
import s from '@/styles/shop.module.css';
import f from '@/styles/storefront.module.css';

// What a shopper sees about one order on the public tracking pages (commerce.order_track_json, migration 873)
export type TrackedOrder = {
  shop: string; slug: string | null; logo_url: string | null; brand_color: string | null; contact_email: string | null;
  number: number; created_at: string; status: 'new' | 'paid' | 'packed' | 'shipped' | 'cancelled' | 'refunded'; channel: string;
  paid_at: string | null; packed_at: string | null; shipped_at: string | null; cancelled_at: string | null;
  payment_method: string; currency: string; subtotal: number; discount: number; shipping: number; tax: number; total: number; refunded: number;
  to_pay: number; pickup: boolean; collect: { token: string; status: string; store: string | null; slot_start: string | null; slot_end: string | null } | null;
  city: string | null; country: string | null; tracking: string | null;
  shipments: TrackedShipment[];
  bank_details: string | null; pay_token: string | null;
  items: { name: string; quantity: number; returned: number; total: number }[];
};

const when = (value: string | null) => (value ? new Date(value).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }) : '');

// One parcel. stage/expected_date/tracking_link/events come from migration 6972; older data may not have them.
export type ShipmentStage = 'booked' | 'picked_up' | 'in_transit' | 'out_for_delivery' | 'failed' | 'delivered' | 'returned' | 'cancelled';
export type TrackedShipment = {
  courier: string | null; awb: string; status: string; created_at: string; delivered_at: string | null;
  stage?: ShipmentStage; expected_date?: string | null; fail_reason?: string | null; tracking_link?: string | null;
  events?: { stage: ShipmentStage; note: string | null; location: string | null; at: string }[];
};

export const STAGE_LABEL: Record<ShipmentStage, string> = {
  booked: 'Label made',
  picked_up: 'Picked up by the courier',
  in_transit: 'On the way',
  out_for_delivery: 'Out for delivery',
  failed: 'Delivery attempt failed',
  delivered: 'Delivered',
  returned: 'Returned to the shop',
  cancelled: 'Cancelled'
};

const dayLabel = (value: string) =>
  new Date(`${value}T12:00:00`).toLocaleDateString(undefined, { weekday: 'long', day: 'numeric', month: 'long' });

// Only https links the shop saved; anything else is not shown as a link.
const safeLink = (value: string | null | undefined) => (value && /^https:\/\/[^\s<>"]+$/.test(value) ? value : null);

function ShipmentCard({ x }: { x: TrackedShipment }) {
  const stage: ShipmentStage = x.stage || (x.delivered_at ? 'delivered' : (x.status as ShipmentStage));
  const open = x.status === 'booked';
  const events = [...(x.events || [])].reverse();
  const link = safeLink(x.tracking_link);
  return (
    <div className="stack" style={{ gap: 8, borderTop: '1px solid var(--border)', paddingTop: 12 }}>
      <p style={{ margin: 0 }}>
        <strong>{STAGE_LABEL[stage] || 'On the way'}</strong>
        <span className="muted small"> · {x.courier || 'Courier'} · tracking number {x.awb}</span>
      </p>
      {open && stage === 'failed' && (
        <p className="small" style={{ margin: 0 }}>
          <Icon name="info" size={14} /> The courier couldn’t deliver{x.fail_reason ? `: ${x.fail_reason}` : ''}. They usually try again; if not, contact the shop below.
        </p>
      )}
      {open && x.expected_date && (
        <p className="small" style={{ margin: 0 }}>Expected by <strong>{dayLabel(x.expected_date)}</strong></p>
      )}
      {link && <div><a className="button" href={link} target="_blank" rel="noopener noreferrer nofollow">Track on the courier’s site</a></div>}
      {events.length > 1 && (
        <ol className="small" style={{ margin: 0, paddingLeft: 18 }} aria-label="Delivery updates">
          {events.map((e, n) => (
            <li key={`${e.stage}-${e.at}-${n}`} style={{ marginBottom: 4 }}>
              <strong>{STAGE_LABEL[e.stage] || e.stage}</strong> <span className="muted">· {when(e.at)}{e.location ? ` · ${e.location}` : ''}</span>
              {e.note && <div className="muted">{e.note}</div>}
            </li>
          ))}
        </ol>
      )}
    </div>
  );
}

const HEADLINE: Record<TrackedOrder['status'], string> = {
  new: 'We have your order',
  paid: 'Your order is paid and being prepared',
  packed: 'Your order is packed',
  shipped: 'Your order is on its way',
  cancelled: 'This order was cancelled',
  refunded: 'This order was refunded'
};


export default function OrderTrack({ order }: { order: TrackedOrder }) {
  const pickup = order.pickup;
  const stopped = order.status === 'cancelled' || order.status === 'refunded';
  const delivered = order.shipments.find((x) => x.delivered_at);
  const steps: { label: string; at: string | null; done: boolean; stop?: boolean }[] = stopped
    ? [
        { label: 'Order placed', at: order.created_at, done: true },
        { label: order.status === 'cancelled' ? 'Cancelled' : 'Refunded', at: order.cancelled_at, done: true, stop: true }
      ]
    : [
        { label: 'Order placed', at: order.created_at, done: true },
        { label: 'Paid', at: order.paid_at, done: !!order.paid_at },
        { label: 'Packed', at: order.packed_at, done: !!order.packed_at || !!order.shipped_at },
        { label: pickup ? 'Collected' : 'Sent', at: order.shipped_at, done: !!order.shipped_at },
        ...(pickup ? [] : [{ label: 'Delivered', at: delivered?.delivered_at || null, done: !!delivered }])
      ];

  return (
    <div className={f.track}>
      <section className="card stack">
        <div>
          <p className="muted small" style={{ margin: 0 }}>Order #{order.number} from {order.shop}</p>
          <h1 style={{ margin: '4px 0 0', fontSize: 'var(--text-2xl)' }}>{pickup && order.status === 'shipped' ? 'You have collected this order' : HEADLINE[order.status]}</h1>
        </div>
        <ol className={f.steps}>
          {steps.map((x) => (
            <li key={x.label} className={x.stop ? `${f.stepDone} ${f.stepStop}` : x.done ? f.stepDone : ''}>
              <span>{x.label}</span>
              <time>{x.done ? when(x.at) : ''}</time>
            </li>
          ))}
        </ol>
        {order.tracking && <p style={{ margin: 0 }}><strong>Tracking:</strong> {order.tracking}</p>}
        {order.shipments.map((x) => <ShipmentCard key={x.awb} x={x} />)}
        {order.collect && (
          <p style={{ margin: 0 }}>
            {order.collect.store ? <>Collect from <strong>{order.collect.store}</strong></> : 'Collect from the shop'}
            {order.collect.slot_start ? ` on ${slotLabel(order.collect.slot_start, order.collect.slot_end)}` : ''}.{' '}
            <Link href={`/shop/collect/${order.collect.token}`}>Your pickup code</Link>
          </p>
        )}
        {!pickup && !stopped && (order.city || order.country) && <p className="muted small" style={{ margin: 0 }}>Going to {[order.city, order.country].filter(Boolean).join(', ')}</p>}
      </section>

      {order.to_pay > 0 && !stopped && (
        <section className="card stack">
          <h2 className={s.title}>Still to pay: {amount(order.to_pay, order.currency)}</h2>
          {order.payment_method === 'bank_transfer' && order.bank_details && <pre className="small" style={{ whiteSpace: 'pre-wrap', margin: 0 }}>{order.bank_details}{`\nReference: order ${order.number}`}</pre>}
          {order.payment_method === 'card_online' && order.pay_token && <div><a className="button primary" href={`/pay/${order.pay_token}`}>Pay by card</a></div>}
          {order.payment_method === 'pay_on_delivery' && <p style={{ margin: 0 }}>{pickup ? 'Pay when you collect it.' : 'Pay when it arrives.'}</p>}
        </section>
      )}

      <section className="card">
        <h2 className={s.title}>What you ordered</h2>
        <ul className={s.rows}>
          {order.items.map((x, n) => (
            <li key={n}>
              <span>{x.quantity} x {x.name}{x.returned > 0 ? ` (${x.returned} returned)` : ''}</span>
              <span className={s.num}>{amount(x.total, order.currency)}</span>
            </li>
          ))}
        </ul>
        <div className={s.totals} style={{ marginTop: 12 }}>
          {Number(order.discount) > 0 && <div><span>Discount</span><span>-{amount(order.discount, order.currency)}</span></div>}
          <div><span>{pickup ? 'Pickup' : 'Shipping'}</span><span>{Number(order.shipping) > 0 ? amount(order.shipping, order.currency) : pickup ? 'No charge' : 'Free'}</span></div>
          <div><span>Tax</span><span>{amount(order.tax, order.currency)}</span></div>
          <div className={s.grand}><span>Total</span><span>{amount(order.total, order.currency)}</span></div>
          {Number(order.refunded) > 0 && <div><span>Refunded</span><span>{amount(order.refunded, order.currency)}</span></div>}
        </div>
      </section>

      <p className="muted small" style={{ margin: 0, textAlign: 'center' }}>
        <Icon name="info" size={14} /> Questions about this order?{' '}
        {order.contact_email ? <>Write to <a href={`mailto:${order.contact_email}`}>{order.contact_email}</a> with order #{order.number}.</> : <>Contact {order.shop} with order #{order.number}.</>}
        {order.slug && <> <Link href={`/shop/${order.slug}`}>Back to the shop</Link></>}
      </p>
    </div>
  );
}
