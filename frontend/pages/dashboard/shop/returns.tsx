import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import RefundForm from '@/components/RefundForm';
import ReturnRiskBadge from '@/components/ReturnRisk';
import ShopNav, { StatusBadge, amount } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import s from '@/styles/shop.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Returns desk: online orders come back at the till. Find the order (number, name, email or phone) or pick a
// return the shopper requested on the shop's site, then refund in one step through commerce.refund_order:
// credit note, items back on the shelf, and the money back from the till, to card, by bank or as store credit.
export default function ShopReturns() {
  return <AppShell><ReturnsApp /></AppShell>;
}

function ReturnsApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [requests, setRequests] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [query, setQuery] = useState('');
  const [found, setFound] = useState<any[] | null>(null);
  const [searching, setSearching] = useState(false);
  const [refunding, setRefunding] = useState<{ detail: any; request?: any } | null>(null);
  // Return risk per order id (commerce.customer_return_risks, migration 1517). Informs only, never blocks a refund.
  const [risk, setRisk] = useState<Record<string, any>>({});
  const loadRisk = useCallback(async (ids: string[]) => {
    const want = Array.from(new Set(ids)).filter(Boolean).slice(0, 200);
    if (!want.length) return;
    try {
      const got = await rpc('commerce', 'customer_return_risks', { p_orders: want });
      setRisk((prev) => ({ ...prev, ...(got || {}) }));
    } catch { /* the badge is a hint; the desk works without it */ }
  }, []);

  const load = useCallback(async () => {
    try {
      const list = await rpc('commerce', 'list_return_requests');
      setRequests(list);
      setError('');
      loadRisk((list || []).filter((r: any) => r.status === 'requested').map((r: any) => r.order_id));
    } catch (err: any) { setError(err.message); }
  }, [loadRisk]);
  useEffect(() => { load(); }, [load]);

  const search = async (e: FormEvent) => {
    e.preventDefault();
    if (!query.trim()) return;
    setSearching(true);
    try {
      const rows = await rpc('commerce', 'list_orders', { p_status: null, p_channel: null, p_search: query.trim() });
      const openRows = (rows || []).filter((o: any) => !['cancelled', 'refunded'].includes(o.status)).slice(0, 20);
      setFound(openRows);
      loadRisk(openRows.map((o: any) => o.id));
    } catch (err: any) { toast.error('Search failed', { detail: err.message }); }
    setSearching(false);
  };

  const open = async (orderId: string, request?: any) => {
    try {
      const detail = await rpc('commerce', 'get_order', { p_order: orderId });
      if (Number(detail.order.paid_amount) - Number(detail.order.refunded) <= 0) { toast.error('Nothing paid on this order yet', { detail: 'Cancel it from Orders instead' }); return; }
      setRefunding({ detail, request });
    } catch (err: any) { toast.error('Order didn’t load', { detail: err.message }); }
  };

  const decide = async (id: string, status: 'refunded' | 'declined') => {
    try { setRequests(await rpc('commerce', 'set_return_request', { p_id: id, p_status: status, p_note: null })); } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  };

  const waiting = (requests || []).filter((r) => r.status === 'requested');
  const head = (
    <div className="page-head">
      <div>
        <h1>Returns desk</h1>
        <p className="muted">Take back online orders at the till. One step makes the credit note, puts the items back on the shelf and gives the money back. Return risk looks at the shopper’s refunds over the last 180 days. It is a hint, not a block.</p>
      </div>
      <Link href="/dashboard/shop/register" className="button">Open register</Link>
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Returns didn’t load" message={error} onRetry={load} /></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <section className="card" aria-labelledby="rt-find">
        <h2 id="rt-find" className={s.title}>Find an order</h2>
        <form className={s.codeRow} onSubmit={search}>
          <input type="search" value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Order number, name, email or phone" aria-label="Find an order" autoFocus />
          <button className="primary" disabled={searching || !query.trim()}>{searching ? 'Finding…' : 'Find'}</button>
        </form>
        {found && (found.length === 0
          ? <p className="muted small" style={{ margin: '10px 0 0' }}>No open orders match. Cancelled and fully refunded orders are left out.</p>
          : (
            <div className="table-wrap" style={{ marginTop: 10 }}>
              <table>
                <thead><tr><th>Order</th><th>Customer</th><th>Return risk</th><th className={s.hidePhone}>Where</th><th>Status</th><th className="num">Total</th><th /></tr></thead>
                <tbody>
                  {found.map((o) => (
                    <tr key={o.id}>
                      <td>#{o.number}<div className="muted small">{new Date(o.created_at).toLocaleDateString()}</div></td>
                      <td className="wrap">{o.customer_name}</td>
                      <td className="wrap">{risk[o.id] ? <ReturnRiskBadge risk={risk[o.id]} /> : <span className="muted small">…</span>}</td>
                      <td className={s.hidePhone}>{o.channel === 'pos' ? 'In store' : 'Online'}</td>
                      <td><StatusBadge status={o.status} /></td>
                      <td className="num">{amount(o.total, o.currency)}</td>
                      <td className="row-actions">{canEdit && <button className="small primary" onClick={() => open(o.id)}>Return items</button>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          ))}
      </section>

      <section className="card" aria-labelledby="rt-req">
        <h2 id="rt-req" className={s.title}>Requested by shoppers <span className="muted small">{waiting.length} waiting · shoppers ask at /store/your-shop/return</span></h2>
        {!requests ? <SkeletonTable rows={3} columns={5} /> : requests.length === 0 ? (
          <EmptyState compact icon="inbox" title="No return requests" line="When a shopper asks to return something on your shop, it shows here with a return code." />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Code</th><th>Order</th><th>Return risk</th><th>Items</th><th className={s.hidePhone}>Reason</th><th>How</th><th>Status</th><th /></tr></thead>
              <tbody>
                {requests.map((r) => (
                  <tr key={r.id}>
                    <td><strong style={{ fontFamily: 'var(--font-mono)' }}>{r.code}</strong><div className="muted small">{new Date(r.created_at).toLocaleDateString()}</div></td>
                    <td className="wrap">#{r.number}<div className="muted small">{r.customer_name}</div></td>
                    <td className="wrap">{r.status !== 'requested' ? <span className="muted small">—</span> : risk[r.order_id] ? <ReturnRiskBadge risk={risk[r.order_id]} /> : <span className="muted small">…</span>}</td>
                    <td className="wrap small">{r.lines.map((l: any) => `${l.quantity} x ${l.name}`).join(', ')}</td>
                    <td className={`wrap small ${s.hidePhone}`}>{r.reason}</td>
                    <td>{r.how === 'store' ? 'At the shop' : 'By post'}</td>
                    <td><span className={`badge ${r.status === 'requested' ? 'pending' : r.status === 'refunded' ? 'paid' : 'void'}`}>{r.status === 'requested' ? 'Waiting' : r.status === 'refunded' ? 'Refunded' : 'Declined'}</span></td>
                    <td className="row-actions">{canEdit && r.status === 'requested' && (
                      <>
                        <button className="small primary" onClick={() => open(r.order_id, r)}>Refund</button>{' '}
                        <button className="small" onClick={async () => { if ((await confirmDialog(`Decline return ${r.code}? The shopper keeps the items and gets no refund.`))) decide(r.id, 'declined'); }}>Decline</button>
                      </>
                    )}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      {refunding && (
        <RefundForm detail={refunding.detail}
          preset={refunding.request ? Object.fromEntries(refunding.request.lines.map((l: any) => [l.line_id, Number(l.quantity)])) : undefined}
          defaultMethod={refunding.request?.how === 'post' ? (refunding.detail.payments[0]?.method === 'bank' ? 'bank' : 'card') : 'cash'}
          defaultReason={refunding.request ? `Return ${refunding.request.code}: ${refunding.request.reason}` : ''}
          onClose={() => setRefunding(null)}
          onDone={async () => { if (refunding.request) await decide(refunding.request.id, 'refunded'); await load(); setFound(null); }} />
      )}
    </div>
  );
}
