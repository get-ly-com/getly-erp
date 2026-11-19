import Link from 'next/link';
import { useState } from 'react';
import { FilterPills, PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import InventoryNav from '@/components/InventoryNav';
import { call, ops, pct, qty, useProcure } from '@/components/OpsKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

export default function Matching() {
  return <AppShell><MatchingApp /></AppShell>;
}

type Filter = 'attention' | 'all';

const stateOf = (order: any) => {
  if (order.held) return { id: 'held', label: 'On hold', cls: 'overdue' };
  const lines = order.lines || [];
  if (lines.some((l: any) => l.stock && Number(l.received) < Number(l.ordered))) return { id: 'goods', label: 'Waiting for goods', cls: 'pending' };
  if (lines.some((l: any) => Number(l.billed) < Number(l.received) || (!l.stock && Number(l.billed_amount) === 0))) return { id: 'bill', label: 'Waiting for the bill', cls: 'pending' };
  return { id: 'matched', label: 'Matched', cls: 'approved' };
};

function MatchingApp() {
  const { data, error, reload } = useProcure<any>('match_overview');
  const [filter, setFilter] = useState<Filter>('attention');
  const { busy, run } = useSubmit();
  const manager = ['owner', 'admin'].includes(data?.role);
  const orders: any[] = data?.orders || [];
  const shown = orders.filter((order) => filter === 'all' || stateOf(order).id !== 'matched');
  const tol = data?.settings;

  const release = (bill: any, order: any) => {
    const note = window.prompt(`Why is it fine to pay ${bill.number} as it is? This is kept with the bill.`);
    if (!note) return;
    run(async () => {
      try {
        await call('release_bill', { p_bill: bill.id, p_note: note });
        await reload();
        toast.success(`${bill.number} released`, { detail: `It can be approved under Bills now (${order.po_number})` });
      } catch (err: any) {
        toast.error('Could not release it', { detail: err.message });
      }
    });
  };

  return (
    <div className="stack">
      <PageHead title="Three-way match" line="Each bill is checked against its purchase order and what actually arrived. Bills that don't match are held until someone looks." />
      <InventoryNav />
      <ErrorNotice message={error} />
      <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'order' : 'orders'} shown</p>

      {data && (
        <div className={ops.callout}>
          <p>
            A bill matches when it's for no more than was received{Number(tol.qty_tolerance_pct) > 0 ? ` (plus ${pct(tol.qty_tolerance_pct)})` : ''} and its prices are within {pct(tol.price_tolerance_pct)} of the order.{' '}
            {!data.receiving_on ? 'Holds start once you record your first delivery under Goods in.'
              : tol.hold_bills ? 'A bill that doesn\'t match is held: it can\'t be approved until an owner or admin releases it with a reason.'
                : 'Holding is turned off, so mismatches are shown but bills can still be approved.'}
            {' '}Change the tolerances under Purchase requests, Approval rules.
          </p>
        </div>
      )}

      <FilterPills<Filter> label="Show" value={filter} onChange={setFilter} options={[
        { id: 'attention', label: 'Needs attention', count: orders.filter((order) => stateOf(order).id !== 'matched').length },
        { id: 'all', label: 'All orders' }
      ]} />

      {!data ? <SkeletonTable rows={4} columns={5} /> : shown.length === 0 ? (
        <div className="card">
          <EmptyState tone={orders.length ? 'done' : 'plain'} icon="invoice" title={orders.length ? 'Everything matches' : 'Nothing to match yet'}
            line={orders.length ? 'Every bill agrees with its order and delivery. Time is yours again.' : 'Orders show here once goods arrive or a bill is drafted from them.'}
            action={orders.length ? undefined : { label: 'Record a delivery', href: '/saas/inventory/receiving' }} />
        </div>
      ) : shown.map((order) => {
        const state = stateOf(order);
        return (
          <section key={order.id} className="card">
            <div className={ops.spread} style={{ marginBottom: 'var(--s-3)' }}>
              <div>
                <h2 style={{ margin: 0 }}>{order.po_number} <span className="muted" style={{ fontWeight: 400 }}>· {order.vendor}</span></h2>
                <div className="muted small">Ordered {formatDate(order.order_date)}{order.receipts.length > 0 && <> · received on {order.receipts.map((r: any) => `${r.number} (${formatDate(r.received_on)})`).join(', ')}</>}</div>
              </div>
              <span className={`badge ${state.cls}`}>{state.label}</span>
            </div>
            <div className="table-wrap">
              <table>
                <thead>
                  <tr><th>Line</th><th className="num">Ordered</th><th className="num">Received</th><th className="num">Billed</th><th>Check</th></tr>
                </thead>
                <tbody>
                  {order.lines.map((line: any) => {
                    const problems = [
                      line.over_received && (Number(line.received) === 0 ? 'Billed, nothing received' : `Billed ${qty(Number(line.billed) - Number(line.received))} more than received`),
                      line.over_ordered && 'Billed more than ordered',
                      line.price_over && `Price ${pct(line.price_diff_pct)} over the order`
                    ].filter(Boolean);
                    return (
                      <tr key={line.match_key}>
                        <td className="wrap">{line.description}</td>
                        <td className="num">{line.stock ? <>{qty(line.ordered)} <span className="muted">at {money(line.po_price, order.currency)}</span></> : money(line.po_amount, order.currency)}</td>
                        <td className="num">
                          {line.stock ? qty(line.received) : Number(line.received) > 0 ? 'Yes' : <span className="muted">No</span>}
                          {Number(line.rejected) > 0 && <span className={ops.sub}>{qty(line.rejected)} rejected</span>}
                        </td>
                        <td className="num">
                          {Number(line.billed_amount) === 0 ? <span className="muted">Not yet</span> : line.stock
                            ? <>{qty(line.billed)} <span className={line.price_over ? ops.bad : 'muted'}>at {money(line.bill_price, order.currency)}</span></>
                            : <span className={line.price_over ? ops.bad : undefined}>{money(line.billed_amount, order.currency)}</span>}
                        </td>
                        <td className="wrap small">
                          {problems.length ? <span className={ops.flag}>{problems.join('. ')}</span>
                            : Number(line.billed_amount) === 0 ? <span className="muted">Waiting for the bill</span> : <span className={ops.ok}>Matches</span>}
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
            {order.bills.length > 0 && (
              <div className="stack" style={{ gap: 'var(--s-2)', marginTop: 'var(--s-3)' }}>
                {order.bills.map((bill: any) => {
                  const held = bill.status === 'draft' && bill.problems.length > 0 && !bill.released;
                  return (
                    <div key={bill.id} className={`${ops.callout} ${held ? ops.danger : bill.released ? ops.warn : bill.status === 'draft' ? '' : ops.good}`}>
                      <div className={ops.spread}>
                        <p>
                          <strong>{bill.number}</strong> for {money(bill.amount, order.currency)}, {bill.status === 'draft' ? 'draft' : `approved (${bill.status})`}
                          {held && ': on hold'}{bill.released && bill.status === 'draft' && `: released by ${bill.released_by || 'a manager'}`}
                        </p>
                        <div className="row-actions">
                          {held && manager && <button className="small" disabled={busy} onClick={() => release(bill, order)}>Release</button>}
                          <Link className="button small" href="/saas/accounting/bills">Open bills</Link>
                        </div>
                      </div>
                      {bill.problems.length > 0 && <ul>{bill.problems.map((p: any, i: number) => <li key={i}>{p.message}</li>)}</ul>}
                      {bill.released && bill.release_note && <p className="small">Reason: {bill.release_note}</p>}
                      {held && !manager && <p className="small">Ask an owner or admin to release it, or ask the supplier for a corrected bill.</p>}
                    </div>
                  );
                })}
              </div>
            )}
          </section>
        );
      })}
    </div>
  );
}
