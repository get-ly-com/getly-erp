import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import { createPortal } from 'react-dom';
import AppShell, { useAccount } from '@/components/AppShell';
import { celebrate } from '@/components/Celebrate';
import Drawer from '@/components/Drawer';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import ShopNav, { PAY_METHOD, StatusBadge, TENDER, UnpaidBadge, amount, cents, printReceipt } from '@/components/ShopNav';
import Segmented from '@/components/ui/Segmented';
import SavedViews, { downloadCsv } from '@/components/ShopViews';
import RefundForm from '@/components/RefundForm';
import { ReturnRiskBox } from '@/components/ReturnRisk';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { isUuid } from '@/lib/api';
import { orderWithFbr } from '@/lib/fbr/client';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

export default function ShopOrders() {
  return <AppShell><OrdersApp /></AppShell>;
}

const MAIN = ['', 'to_ship', 'unpaid', 'shipped'];
const FILTERS: [string, string][] = [
  ['', 'All'], ['to_ship', 'To ship'], ['unpaid', 'Unpaid'], ['new', 'New'], ['paid', 'Paid'], ['packed', 'Packed'],
  ['shipped', 'Shipped'], ['cancelled', 'Cancelled'], ['refunded', 'Refunded']
];

function OrdersApp() {
  const router = useRouter();
  const [rows, setRows] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [status, setStatus] = useState('');
  const [channel, setChannel] = useState('');
  const [search, setSearch] = useState('');
  const [openId, setOpenId] = useState<string | null>(null);

  useEffect(() => {
    if (!router.isReady) return;
    const q = router.query;
    if (typeof q.status === 'string' && FILTERS.some(([key]) => key === q.status)) setStatus(q.status);
    if (q.channel === 'online' || q.channel === 'pos') setChannel(q.channel);
    if (typeof q.id === 'string' && isUuid(q.id)) setOpenId(q.id);
  }, [router.isReady]);

  const load = useCallback(async () => {
    try {
      setRows(await rpc('commerce', 'list_orders', { p_status: status || null, p_channel: channel || null, p_search: search.trim() || null }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [status, channel, search]);
  useEffect(() => {
    const timer = window.setTimeout(load, search ? 250 : 0);
    return () => window.clearTimeout(timer);
  }, [load]);

  // Status and channel live in the URL so a filtered list can be shared or bookmarked
  const setFilter = (key: 'status' | 'channel', value: string) => {
    if (key === 'status') setStatus(value); else setChannel(value);
    const query = { ...router.query };
    if (value) query[key] = value; else delete query[key];
    router.replace({ pathname: router.pathname, query }, undefined, { shallow: true });
  };
  const filtered = !!(status || channel || search.trim());
  const clear = () => { setSearch(''); setStatus(''); setChannel(''); const query = { ...router.query }; delete query.status; delete query.channel; router.replace({ pathname: router.pathname, query }, undefined, { shallow: true }); };
  const unpaidShown = rows ? rows.filter((o) => !o.paid_at && !['cancelled', 'refunded'].includes(o.status)).length : 0;
  const shownTotal = rows ? rows.reduce((sum, o) => sum + Number(o.total || 0), 0) : 0;
  const shownCur = rows?.[0]?.currency;

  const open = (id: string | null) => {
    setOpenId(id);
    const query = { ...router.query };
    if (id) query.id = id; else delete query.id;
    router.replace({ pathname: router.pathname, query }, undefined, { shallow: true });
  };

  return (
    <div className="stack">
      <ShopNav />
      <div className="page-head">
        <div>
          <h1>Orders</h1>
          <p className="muted">Online orders and register sales. Each one has its own invoice in Accounting.</p>
        </div>
        <button type="button" className="always" disabled={!rows?.length} onClick={() => downloadCsv(`orders-${new Date().toISOString().slice(0, 10)}.csv`,
          ['Order', 'Date', 'Customer', 'City', 'Where', 'Payment', 'Status', 'Paid', 'Items', 'Total', 'Refunded', 'Currency'],
          (rows || []).map((o) => [o.number, o.created_at, o.customer_name, o.city, o.channel === 'pos' ? 'In store' : 'Online', PAY_METHOD[o.payment_method] || o.payment_method,
            o.status, o.paid_at ? 'Yes' : 'No', o.items, o.total, o.refunded, o.currency]))}>Export CSV</button>
      </div>

      <div className="card">
        <SavedViews list="shop-orders" canSave current={{ status, channel, search }}
          onApply={(v: any) => { setSearch(v.search || ''); setFilter('status', v.status || ''); setFilter('channel', v.channel || ''); }} />
        <div className={s.filterBar}>
          <div className={s.segScroll}>
            <Segmented label="Status" value={MAIN.includes(status) ? status : 'more'} onChange={(v) => v !== 'more' && setFilter('status', v)}
              options={[...FILTERS.filter(([key]) => MAIN.includes(key)).map(([value, label]) => ({ value, label })), ...(MAIN.includes(status) ? [] : [{ value: 'more', label: FILTERS.find(([k]) => k === status)?.[1] || 'More' }])]} />
          </div>
          <select value={MAIN.includes(status) ? '' : status} onChange={(e) => setFilter('status', e.target.value)} aria-label="Other status" style={{ width: 'auto', flex: '0 0 auto' }}>
            <option value="">Other status…</option>
            {FILTERS.filter(([key]) => !MAIN.includes(key)).map(([key, label]) => <option key={key} value={key}>{label}</option>)}
          </select>
          <Segmented label="Where" value={channel} onChange={(v) => setFilter('channel', v)}
            options={[{ value: '', label: 'Everywhere' }, { value: 'online', label: 'Online' }, { value: 'pos', label: 'In store' }]} />
          <input type="search" value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Name, email or order number" aria-label="Search orders" />
        </div>
        {rows && rows.length > 0 && (
          <div className={s.resultLine}>
            <span><b className={s.num}>{rows.length}</b> {rows.length === 1 ? 'order' : 'orders'} · <span className={s.num}>{amount(shownTotal, shownCur)}</span>{unpaidShown > 0 && status !== 'unpaid' && <> · <button type="button" className="link always" onClick={() => setFilter('status', 'unpaid')}>{unpaidShown} unpaid</button></>}</span>
            {filtered && <button type="button" className="small ghost always" onClick={clear}>Clear filters</button>}
          </div>
        )}

        <p className="sr-only" role="status" aria-live="polite">{rows ? `${rows.length} ${rows.length === 1 ? 'order' : 'orders'} shown` : ''}</p>
        {error ? <ErrorNotice title="Orders didn’t load" message={error} onRetry={load} />
          : !rows ? <SkeletonTable rows={6} columns={6} />
          : rows.length === 0 ? (
            status === 'to_ship'
              ? <EmptyState compact tone="done" icon="check" title="Nothing to ship" line="Every online order is on its way. Time is yours again." />
              : filtered
                ? <EmptyState compact icon="search" title="No orders match" line="Try another status, or clear the filters to see every order." action={{ label: 'Clear filters', onClick: clear }} />
                : <EmptyState compact icon="invoice" title="No orders yet" line="Orders from your online shop and sales from the register show up here." action={{ label: 'Open register', href: '/dashboard/shop/register' }} />
          ) : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Order</th><th>Customer</th><th className={s.hidePhone}>Where</th><th className={s.hidePhone}>Payment</th><th>Status</th><th className={`num ${s.hidePhone}`}>Items</th><th className="num">Total</th></tr></thead>
                <tbody>
                  {rows.map((o) => (
                    <tr key={o.id} onClick={() => open(o.id)} style={{ cursor: 'pointer' }}>
                      <td><button type="button" className="link always" onClick={(e) => { e.stopPropagation(); open(o.id); }}>#{o.number}</button><div className="muted small">{new Date(o.created_at).toLocaleString()}</div></td>
                      <td className="wrap">{o.customer_name}{o.city && <div className="muted small">{o.city}</div>}</td>
                      <td className={s.hidePhone}>{o.channel === 'pos' ? 'In store' : 'Online'}</td>
                      <td className={s.hidePhone}>{PAY_METHOD[o.payment_method] || o.payment_method}</td>
                      <td><StatusBadge status={o.status} /> <UnpaidBadge order={o} /></td>
                      <td className={`num ${s.hidePhone}`}>{o.items}</td>
                      <td className="num">{amount(o.total, o.currency)}{Number(o.refunded) > 0 && <div className="muted small">{amount(o.refunded, o.currency)} refunded</div>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
      </div>

      <OrderDrawer id={openId} onClose={() => open(null)} onChanged={load} />
    </div>
  );
}

function OrderDrawer({ id, onClose, onChanged }: { id: string | null; onClose: () => void; onChanged: () => void }) {
  const drawerRouter = useRouter();
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [detail, setDetail] = useState<any>(null);
  const [error, setError] = useState('');
  const [dialog, setDialog] = useState<'' | 'paid' | 'ship' | 'cancel' | 'refund'>('');
  // Profit and cash-on-delivery history for this order (commerce.order_insight, migration 1508)
  const [insight, setInsight] = useState<any>(null);
  // The shopper's refund history (commerce.customer_return_risk, migration 1517). Informs only.
  const [risk, setRisk] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    if (!id) return;
    try {
      const [d, ins, rk] = await Promise.all([
        rpc('commerce', 'get_order', { p_order: id }),
        rpc('commerce', 'order_insight', { p_order: id }).catch(() => null),
        rpc('commerce', 'customer_return_risk', { p_order: id }).catch(() => null)
      ]);
      setDetail(d);
      setInsight(ins);
      setRisk(rk);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [id]);
  useEffect(() => { setDetail(null); setError(''); load(); }, [load]);

  const changed = async () => { await load(); onChanged(); };

  const pack = () => run(async () => {
    try {
      await rpc('commerce', 'set_order_status', { p_order: id, p_status: 'packed', p_tracking: null });
      toast.success('Marked as packed', { detail: `Order #${detail.order.number}` });
      await changed();
    } catch (err: any) {
      toast.error('Not changed', { detail: err.message });
    }
  });

  const o = detail?.order;
  const cur = o?.currency;
  const open = o && !['cancelled', 'refunded'].includes(o.status);
  const payLink = detail?.pay_token ? `${typeof window === 'undefined' ? '' : window.location.origin}/pay/${detail.pay_token}` : '';

  // One clear next step: get paid first (unless the shopper pays on delivery), then pack, then ship
  const pickup = typeof o?.note === 'string' && /^PICKUP/i.test(o.note);
  const next = !o || o.channel !== 'online' || !open ? ''
    : !o.paid_at && o.payment_method !== 'pay_on_delivery' ? 'paid'
    : ['new', 'paid'].includes(o.status) ? 'pack'
    : o.status === 'packed' ? 'ship'
    : !o.paid_at ? 'paid' : '';
  const NEXT: Record<string, string> = {
    paid: o?.payment_method === 'bank_transfer' ? 'Waiting for the bank transfer. Mark it paid when the money lands.' : 'Waiting for payment. Mark it paid when the money is in.',
    pack: pickup ? `${o?.paid_at ? 'Paid. ' : ''}Pack it and set it aside for collection.` : 'Ready to pack. Pick the items and pack the box.',
    ship: pickup ? 'Packed. Mark it collected when the shopper picks it up.' : 'Packed. Hand it to the courier and add the tracking number.'
  };
  const reached = o ? [true, !!o.paid_at, !!o.packed_at || ['packed', 'shipped'].includes(o.status), o.status === 'shipped'] : [];
  const current = reached.lastIndexOf(true);

  // Change order: a draft copy; sending it cancels this order and makes the changed one
  const changeOrder = async () => {
    if (!o) return;
    try {
      const draft: any = await rpc('commerce', 'draft_from_order', { p_order: o.id });
      drawerRouter.push({ pathname: '/dashboard/shop/drafts', query: { id: draft.id } });
    } catch (err: any) {
      toast.error('This order can’t be changed', { detail: err.message });
    }
  };
  const footer = o && canEdit && open ? (
    <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
      {o.channel === 'online' && !o.paid_at && <button className={next === 'paid' ? 'primary' : ''} onClick={() => setDialog('paid')}>Mark paid</button>}
      {o.channel === 'online' && ['new', 'paid'].includes(o.status) && <button className={next === 'pack' ? 'primary' : ''} onClick={pack} disabled={busy}>Mark packed</button>}
      {o.channel === 'online' && ['new', 'paid', 'packed'].includes(o.status) && <button className={next === 'ship' ? 'primary' : ''} onClick={() => setDialog('ship')}>{pickup ? 'Mark collected' : 'Mark shipped'}</button>}
      {Number(o.paid_amount) - Number(o.refunded) > 0 && <button onClick={() => setDialog('refund')}>Refund or return</button>}
      {o.channel === 'online' && Number(o.paid_amount) === 0 && !o.paid_at && o.status !== 'shipped' && (
        <button onClick={changeOrder} disabled={busy} title="Opens a draft copy. Sending it replaces this order.">Change order</button>
      )}
      {Number(o.paid_amount) === 0 && o.status !== 'shipped' && <button className="danger" onClick={() => setDialog('cancel')}>Cancel order</button>}
    </div>
  ) : undefined;

  return (
    <>
    <Drawer open={!!id} onClose={onClose} width={560}
      title={o ? `${o.channel === 'pos' ? 'Sale' : 'Order'} #${o.number}` : 'Order'}
      subtitle={o ? <><StatusBadge status={o.status} /> {o.paid_at ? <span className="badge paid">Paid</span> : open && <span className="badge unpaid">Unpaid</span>}</> : undefined}
      footer={footer}>
      {error ? <ErrorNotice title="This order didn’t load" message={error} onRetry={load} />
        : !o ? <SkeletonTable rows={4} columns={2} /> : (
          <>
            {o.channel === 'online' && (
              <ol className={`${s.stepper} ${open ? '' : s.stopped}`} aria-label="Order progress">
                {['Placed', 'Paid', 'Packed', pickup ? 'Collected' : 'Shipped'].map((label, n) => (
                  <li key={label} className={`${reached[n] ? s.on : ''} ${n === current && open ? s.cur : ''}`}>
                    <b aria-hidden="true" />{label}<span className="sr-only">{reached[n] ? ' (done)' : ''}</span>
                  </li>
                ))}
              </ol>
            )}
            {insight && insight.cod_unpaid_cancelled > 0 && o.payment_method === 'pay_on_delivery' && open && (
              <div className={s.nextStep} role="alert" style={{ background: 'var(--warn-soft)', color: 'var(--warn)' }}>
                <span><strong>Pay-on-delivery risk:</strong> this shopper cancelled {insight.cod_unpaid_cancelled} earlier pay-on-delivery {insight.cod_unpaid_cancelled === 1 ? 'order' : 'orders'} without paying{insight.cod_paid ? `, and paid for ${insight.cod_paid}` : ''}. Consider asking for payment before you send it.</span>
              </div>
            )}
            {next && canEdit && <div className={s.nextStep} role="note"><span><strong>Next:</strong> {NEXT[next]}</span></div>}
            {!open && o.channel === 'online' && <div className={s.nextStep} role="note"><span>This order was {o.status}. Nothing more to do.</span></div>}
            <dl className={s.facts}>
              <dt>Customer</dt><dd>{o.customer_name}{o.email && <div className="muted small">{o.email}{o.phone ? ` · ${o.phone}` : ''}</div>}</dd>
              {o.channel === 'online' && (pickup
                ? <><dt>Delivery</dt><dd>Customer collects</dd></>
                : <><dt>Ship to</dt><dd>{[o.address_line1, o.address_line2, o.city, o.postcode, o.country].filter(Boolean).join(', ') || <span className="muted">No address given</span>}</dd></>)}
              <dt>Payment</dt><dd>{PAY_METHOD[o.payment_method] || o.payment_method}</dd>
              {detail.invoice && <><dt>Invoice</dt><dd><Link href={`/dashboard/accounting/invoice/${detail.invoice.id}`}>{detail.invoice.number}</Link> <span className="muted small">{detail.invoice.status}{Number(detail.invoice.balance) > 0 ? `, ${amount(detail.invoice.balance, cur)} owed` : ''}</span></dd></>}
              {!detail.invoice && <><dt>Invoice</dt><dd className="muted">Not found in Accounting</dd></>}
              {detail.shift_number && <><dt>Register</dt><dd>Shift {detail.shift_number}{detail.created_by ? `, by ${detail.created_by}` : ''}</dd></>}
              {o.tracking && <><dt>Tracking</dt><dd>{o.tracking}</dd></>}
              {o.note && <><dt>Note</dt><dd>{o.note}</dd></>}
              {Array.isArray(o.personal) && o.personal.length > 0 && <><dt>Personalisation</dt><dd>{o.personal.map((x: any) => (
                <div key={x.item_id}><strong>{x.name}</strong>: {Object.entries(x.values || {}).map(([k, v]) => `${k}: ${String(v)}`).join(' · ')}</div>
              ))}</dd></>}
              {o.cancel_reason && <><dt>Cancelled</dt><dd>{o.cancel_reason}</dd></>}
              {o.customer_id && detail.points_balance !== null && detail.points_balance !== undefined && <><dt>Points</dt><dd>{o.points_earned} earned here · {detail.points_balance} now</dd></>}
            </dl>
            {payLink && (
              <div className={s.linkBox} style={{ marginBottom: 12 }}>
                <span className="muted small">Card pay link</span><code>{payLink}</code>
                <button className="small always" onClick={() => navigator.clipboard?.writeText(payLink).then(() => toast.success('Pay link copied'))}>Copy</button>
              </div>
            )}

            <div className="table-wrap">
              <table>
                <thead><tr><th>Item</th><th className="num">Qty</th><th className="num">Price</th><th className="num">Total</th></tr></thead>
                <tbody>
                  {detail.lines.map((l: any) => (
                    <tr key={l.id}>
                      <td className="wrap">{l.name}{Number(l.discount) > 0 && <div className="muted small">{amount(l.discount, cur)} off</div>}{l.returned > 0 && <div className="muted small">{l.returned} returned</div>}</td>
                      <td className="num">{l.quantity}</td>
                      <td className="num">{amount(l.unit_price, cur)}</td>
                      <td className="num">{amount(l.net, cur)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <div className={s.totals} style={{ marginTop: 12 }}>
              <div><span>Subtotal</span><span>{amount(o.subtotal, cur)}</span></div>
              {Number(o.shipping) > 0 && <div><span>Shipping</span><span>{amount(o.shipping, cur)}</span></div>}
              <div><span>Tax</span><span>{amount(o.tax, cur)}</span></div>
              {Number(o.points_value) > 0 && <div><span>Points used ({o.points_redeemed})</span><span>−{amount(o.points_value, cur)}</span></div>}
              <div className={s.grand}><span>Total</span><span>{amount(cents(Number(o.total) - Number(o.points_value)), cur)}</span></div>
              {Number(o.refunded) > 0 && <div><span>Refunded</span><span>−{amount(o.refunded, cur)}</span></div>}
            </div>
            {insight && o.status !== 'cancelled' && (
              <div className={s.profitBox} aria-label="Profit on this order">
                <div><span>Cost of goods{insight.cost_estimated ? ' (estimated from average cost)' : ''}</span><span>−{amount(insight.cost_of_goods, cur)}</span></div>
                <div className={s.profitLine}><span>Profit on this order</span><span style={{ color: Number(insight.profit) >= 0 ? 'var(--good)' : 'var(--danger)' }}>{amount(insight.profit, cur)}{insight.margin_pct != null ? ` · ${insight.margin_pct}%` : ''}</span></div>
                <small className="muted">Before card fees and your own delivery costs. Tax is not counted as income.</small>
              </div>
            )}
            {risk && (o.channel === 'online' || risk.refunds > 0) && <ReturnRiskBox risk={risk} />}

            <h4 className={s.section}>History</h4>
            <ul className={s.timeline}>
              <li><span>{o.channel === 'pos' ? 'Sold at the register' : 'Ordered online'}</span><span className="muted">{new Date(o.created_at).toLocaleString()}</span></li>
              {detail.payments.map((p: any) => (
                <li key={p.id}><span>{TENDER[p.method] || p.method} {amount(p.amount, cur)}{p.tendered ? `, ${amount(p.tendered, cur)} taken, ${amount(p.change, cur)} change` : ''}{p.reference ? ` · ${p.reference}` : ''}</span><span className="muted">{new Date(p.created_at).toLocaleString()}</span></li>
              ))}
              {o.packed_at && o.channel === 'online' && <li><span>Packed</span><span className="muted">{new Date(o.packed_at).toLocaleString()}</span></li>}
              {o.shipped_at && <li><span>Shipped</span><span className="muted">{new Date(o.shipped_at).toLocaleString()}</span></li>}
              {detail.refunds.map((r: any) => (
                <li key={r.id}><span>Refund {amount(r.amount, cur)} to {TENDER[r.method] || r.method}{r.restocked ? ', back on the shelf' : ''} · {r.reason}</span><span className="muted">{new Date(r.created_at).toLocaleString()}</span></li>
              ))}
              {detail.fbr && detail.fbr.status !== 'demo' && <li><span>FBR invoice {detail.fbr.fbr_number || (detail.fbr.status === 'rejected' ? 'rejected by FBR (see the FBR page)' : 'waiting to report')}</span><span className="muted">{detail.fbr.environment === 'sandbox' ? 'FBR sandbox' : 'FBR'}</span></li>}
              {o.cancelled_at && <li><span>Cancelled, stock put back</span><span className="muted">{new Date(o.cancelled_at).toLocaleString()}</span></li>}
            </ul>
            <div className="form-actions">
              <button className="always" onClick={async () => {
                const win = detail.fbr && detail.fbr.status !== 'accepted' ? await orderWithFbr(o.id).catch(() => detail) : detail;
                if (!printReceipt(win)) toast.error('The receipt window was blocked', { detail: 'Allow pop-ups for this site, then try again' });
              }}>Print receipt</button>
              {o.status !== 'cancelled' && (
                <Link href={`/dashboard/shop/evidence/${o.id}`} target="_blank" rel="noopener" className="button always"
                  title="A printable page with everything a card dispute reply needs">Dispute evidence</Link>
              )}
            </div>
          </>
        )}

    </Drawer>
    {/* Drawn over the drawer, outside it, so the drawer's focus trap leaves them alone */}
    {dialog && o && createPortal(
      <div className={s.over}>
        {dialog === 'paid' && <PaidForm order={o} onClose={() => setDialog('')} onDone={changed} />}
        {dialog === 'ship' && <ShipForm order={o} onClose={() => setDialog('')} onDone={changed} />}
        {dialog === 'cancel' && <CancelForm order={o} onClose={() => setDialog('')} onDone={changed} />}
        {dialog === 'refund' && <RefundForm detail={detail} onClose={() => setDialog('')} onDone={changed} />}
      </div>,
      document.body
    )}
    </>
  );
}

function PaidForm({ order, onClose, onDone }: { order: any; onClose: () => void; onDone: () => void }) {
  const [method, setMethod] = useState(order.payment_method === 'bank_transfer' ? 'bank' : 'cash');
  const [reference, setReference] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('commerce', 'mark_order_paid', { p_order: order.id, p_method: method, p_reference: reference || null });
        toast.success('Payment recorded', { detail: `Order #${order.number} is paid` });
        celebrate({});
        await onDone();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Mark order #${order.number} paid`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">This records the rest of the invoice as paid today, in the account set for that kind of payment.</p>
        <div className="form-grid">
          <label>How it was paid
            <select value={method} onChange={(e) => setMethod(e.target.value)}>
              <option value="bank">Bank transfer</option>
              <option value="cash">Cash</option>
              <option value="card">Card</option>
            </select>
          </label>
          <label>Reference<input maxLength={200} value={reference} onChange={(e) => setReference(e.target.value)} placeholder="Optional" /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy}>Record payment</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function ShipForm({ order, onClose, onDone }: { order: any; onClose: () => void; onDone: () => void }) {
  const [tracking, setTracking] = useState(order.tracking || '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('commerce', 'set_order_status', { p_order: order.id, p_status: 'shipped', p_tracking: tracking || null });
        toast.success('Marked as shipped', { detail: `Order #${order.number}` });
        await onDone();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Ship order #${order.number}`} onClose={onClose}>
      <form onSubmit={submit}>
        {!order.paid_at && <p className="notice">This order isn’t paid yet. That’s fine for pay on delivery: mark it paid when the money arrives.</p>}
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Carrier and tracking number<input maxLength={200} value={tracking} onChange={(e) => setTracking(e.target.value)} placeholder="Optional, for example UPS 1Z999..." /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy}>Mark shipped</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function CancelForm({ order, onClose, onDone }: { order: any; onClose: () => void; onDone: () => void }) {
  const [reason, setReason] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('commerce', 'cancel_order', { p_order: order.id, p_reason: reason });
        toast.success('Order cancelled', { detail: 'The stock is back on the shelf and the invoice is void' });
        await onDone();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Cancel order #${order.number}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">The items go back into stock and the invoice is voided, so the sale comes off the books.</p>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Reason<input required maxLength={300} value={reason} onChange={(e) => setReason(e.target.value)} placeholder="e.g. customer asked to cancel" autoFocus /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="danger" disabled={busy}>Cancel order</button><button type="button" onClick={onClose}>Keep it</button></div>
      </form>
    </Modal>
  );
}

