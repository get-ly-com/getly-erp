import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import RevenueNav from '@/components/RevenueNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { ORDER_STATUS, cur, day, errorText, pill } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';

export default function Orders() {
  return <AppShell><OrdersApp /></AppShell>;
}

type Order = { id: string; number: number; status: string; order_date: string; currency: string; subtotal: number; total: number; customer: string;
  quote_id: string | null; quote_number: string | null; invoice_id: string | null; invoice_number: string | null; invoice_status: string | null; revenue_contract_id: string | null };

function OrdersApp() {
  const canEdit = useAccount()?.canEdit !== false;
  const [orders, setOrders] = useState<Order[] | null>(null);
  const [error, setError] = useState('');
  const [openOrder, setOpenOrder] = useState<Order | null>(null);

  const load = useCallback(async () => {
    try {
      setOrders(await rpc<Order[]>('revenue', 'orders_list'));
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const { busy, run } = useSubmit();
  const act = (fn: string, order: Order, done: string, detail: string) => run(async () => {
    try {
      await rpc('revenue', fn, { p_order: order.id });
      toast.success(done, { detail });
      await load();
    } catch (err) { toast.error('That didn’t work', { detail: errorText(err) }); }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Sales orders</h1>
        <p className="muted">Quote, then order, then invoice. Accept a sent quote as an order from the quote page; invoice it here when you are ready to bill.</p>
      </div>
      <Link href="/saas/crm/quotes" className="button">Go to quotes</Link>
    </div>
  );

  if (error && !orders) return <div className="stack"><RevenueNav />{head}<ErrorNotice title="Orders didn’t load" message={error} onRetry={load} /></div>;
  if (!orders) return <div className="stack"><RevenueNav />{head}<SkeletonTable rows={4} columns={7} /></div>;

  return (
    <div className="stack">
      <RevenueNav />
      {head}
      <p className="sr-only" role="status" aria-live="polite">{orders.length} {orders.length === 1 ? 'order' : 'orders'}, {orders.filter((o) => o.status === 'open').length} open</p>
      {orders.length === 0 ? (
        <div className="card"><EmptyState icon="quote" title="No orders yet" line="Open a sent quote and choose Accept as an order." action={{ label: 'Go to quotes', href: '/saas/crm/quotes' }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Order</th><th>Customer</th><th>Date</th><th>Quote</th><th className="num">Total</th><th>Invoice</th><th>Status</th><th /></tr></thead>
            <tbody>
              {orders.map((o) => {
                const [cls, label] = pill(ORDER_STATUS, o.status);
                const name = `SO-${String(o.number).padStart(4, '0')}`;
                return (
                  <tr key={o.id} onClick={(ev) => { if (!(ev.target as HTMLElement).closest('a,button')) setOpenOrder(o); }}
                    onKeyDown={(ev) => { if (ev.target === ev.currentTarget && (ev.key === 'Enter' || ev.key === ' ')) { ev.preventDefault(); setOpenOrder(o); } }}
                    tabIndex={0} aria-label={`Open ${name} details`} style={{ cursor: 'pointer' }}>
                    <td><strong>{name}</strong></td>
                    <td className="wrap">{o.customer}</td>
                    <td>{day(o.order_date)}</td>
                    <td>{o.quote_id ? <Link href={`/saas/crm/quote/${o.quote_id}`}>{o.quote_number}</Link> : '-'}</td>
                    <td className="num">{cur(o.total, o.currency)}</td>
                    <td>{o.invoice_id ? <><Link href={`/saas/accounting/invoice/${o.invoice_id}`}>{o.invoice_number}</Link> <span className={`badge ${o.invoice_status}`}>{o.invoice_status}</span></> : <span className="muted">Not yet</span>}</td>
                    <td><span className={`badge ${cls}`}>{label}</span></td>
                    <td>
                      <div className="row-actions">
                        {o.revenue_contract_id && <Link className="button small" href={`/saas/revenue/contracts/${o.revenue_contract_id}`}>Revenue</Link>}
                        {canEdit && o.status === 'open' && <>
                          <button className="small primary" disabled={busy} onClick={() => act('invoice_order', o, 'Invoice drafted', `${name} is ready to send from Accounting`)}>Create invoice</button>
                          <button className="small danger" disabled={busy} onClick={() => { if (window.confirm(`Cancel ${name}?`)) act('cancel_order', o, 'Order cancelled', name); }}>Cancel</button>
                        </>}
                      </div>
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
      <Drawer open={!!openOrder} title={openOrder ? `SO-${String(openOrder.number).padStart(4, '0')}` : ''} subtitle={openOrder?.customer} onClose={() => setOpenOrder(null)}>
        {openOrder && (
          <div className="stack">
            <dl className="stack" style={{ margin: 0 }}>
              <div><dt className="muted small">Status</dt><dd style={{ margin: 0 }}><span className={`badge ${pill(ORDER_STATUS, openOrder.status)[0]}`}>{pill(ORDER_STATUS, openOrder.status)[1]}</span></dd></div>
              <div><dt className="muted small">Order date</dt><dd style={{ margin: 0 }}>{day(openOrder.order_date)}</dd></div>
              <div><dt className="muted small">Subtotal</dt><dd style={{ margin: 0 }}>{cur(openOrder.subtotal, openOrder.currency)}</dd></div>
              <div><dt className="muted small">Total</dt><dd style={{ margin: 0 }}>{cur(openOrder.total, openOrder.currency)}</dd></div>
              <div><dt className="muted small">Invoice</dt><dd style={{ margin: 0 }}>{openOrder.invoice_id ? <>{openOrder.invoice_number} <span className={`badge ${openOrder.invoice_status}`}>{openOrder.invoice_status}</span></> : 'Not yet'}</dd></div>
            </dl>
            <div className="row-actions">
              {openOrder.quote_id && <Link className="button small" href={`/saas/crm/quote/${openOrder.quote_id}`}>Open quote {openOrder.quote_number}</Link>}
              {openOrder.invoice_id && <Link className="button small" href={`/saas/accounting/invoice/${openOrder.invoice_id}`}>Open invoice</Link>}
              {openOrder.revenue_contract_id && <Link className="button small" href={`/saas/revenue/contracts/${openOrder.revenue_contract_id}`}>Revenue schedule</Link>}
            </div>
          </div>
        )}
      </Drawer>
    </div>
  );
}
