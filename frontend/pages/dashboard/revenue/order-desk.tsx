import { Fragment, useEffect, useMemo, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import RevenueNav from '@/components/RevenueNav';
import { SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { rpc } from '@/lib/db';
import { cur, day, errorText } from '@/lib/revenue';

// Order desk (8200): every open order from every channel in one place, and which to work on first.
// revenue.od8200_all_orders and revenue.od8200_priorities. Read only: nothing here changes an order.

type Order = { source: string; id: string; ref: string; channel: string; customer: string; order_date: string;
  days_waiting: number; total: number; currency: string; status: string; paid?: boolean };
type Ranked = Order & { score: number; held: boolean; route_to: string | null; why: string[] };
type Channel = { channel: string; orders: number; value: number; oldest_days: number };

export default function OrderDesk() {
  return <AppShell><DeskApp /></AppShell>;
}

function DeskApp() {
  const [view, setView] = useState<'first' | 'all'>('first');
  const [all, setAll] = useState<{ channels: Channel[]; orders: Order[] } | null>(null);
  const [ranked, setRanked] = useState<{ rules_active: number; orders: Ranked[] } | null>(null);
  const [error, setError] = useState('');
  const [channel, setChannel] = useState('');
  const [open, setOpen] = useState<string | null>(null);

  const load = async () => {
    try {
      const [a, r] = await Promise.all([
        rpc<{ channels: Channel[]; orders: Order[] }>('revenue', 'od8200_all_orders'),
        rpc<{ rules_active: number; orders: Ranked[] }>('revenue', 'od8200_priorities')
      ]);
      setAll(a); setRanked(r); setError('');
    } catch (err) {
      setError(errorText(err));
    }
  };
  useEffect(() => { load(); }, []);

  const orders = useMemo(() => (all?.orders || []).filter((o) => !channel || o.channel === channel), [all, channel]);
  const first = useMemo(() => (ranked?.orders || []).filter((o) => !channel || o.channel === channel), [ranked, channel]);
  const loading = !all && !error;

  return (
    <div className="stack">
      <PageHead title="Order desk" line="Every open order from every place you sell, and which ones to work on first." />
      <RevenueNav />
      {error && <ErrorNotice title="Could not load your orders" message={error} onRetry={load} />}
      {loading ? <SkeletonTable rows={6} columns={6} /> : all && all.orders.length === 0 ? (
        <EmptyState icon="inbox" title="No open orders" line="Sales orders, shop orders and marketplace orders that still need work show up here." />
      ) : all && (
        <>
          <div className="card stack">
            <h2>By channel</h2>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Channel</th><th>Open orders</th><th>Value</th><th>Oldest waiting</th><th /></tr></thead>
                <tbody>
                  {all.channels.map((c) => (
                    <tr key={c.channel}>
                      <td>{c.channel}</td><td>{c.orders}</td><td>{cur(c.value)}</td><td>{c.oldest_days} days</td>
                      <td><button type="button" className="small ghost" onClick={() => setChannel(channel === c.channel ? '' : c.channel)}>
                        {channel === c.channel ? 'Show all' : 'Only this'}</button></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>

          <div className="card stack">
            <div className="report-filters">
              <Segmented label="Show" value={view} onChange={setView} options={[{ value: 'first', label: 'Work first' }, { value: 'all', label: 'All open orders' }]} />
              {channel && <span className="muted small">Showing {channel} only</span>}
            </div>
            {view === 'first' ? (
              <>
                <p className="muted small">
                  Score: up to 40 points for days waiting, up to 30 for order size, 10 if already paid, plus your order rules
                  ({ranked?.rules_active ?? 0} active). Orders a rule holds for a check are listed last.
                </p>
                <div className="table-wrap">
                  <table>
                    <thead><tr><th>Score</th><th>Order</th><th>Channel</th><th>Customer</th><th>Waiting</th><th>Total</th><th>Next step</th><th /></tr></thead>
                    <tbody>
                      {first.map((o) => (
                        <Fragment key={o.source + o.id}>
                          <tr>
                            <td><strong>{o.score}</strong></td><td>{o.ref}</td><td>{o.channel}</td><td>{o.customer}</td>
                            <td>{o.days_waiting} days</td><td>{cur(o.total, o.currency)}</td>
                            <td>{o.held ? 'Hold for a check' : o.route_to ? `Send to ${o.route_to}` : 'Ready to work'}</td>
                            <td><button type="button" className="small ghost" aria-expanded={open === o.id} onClick={() => setOpen(open === o.id ? null : o.id)}>Why?</button></td>
                          </tr>
                          {open === o.id && (
                            <tr><td colSpan={8}><ul className="small">{o.why.map((w, i) => <li key={i}>{w}</li>)}</ul></td></tr>
                          )}
                        </Fragment>
                      ))}
                    </tbody>
                  </table>
                </div>
              </>
            ) : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Order</th><th>Channel</th><th>Customer</th><th>Date</th><th>Status</th><th>Total</th></tr></thead>
                  <tbody>
                    {orders.map((o) => (
                      <tr key={o.source + o.id}>
                        <td>{o.ref}</td><td>{o.channel}</td><td>{o.customer}</td><td>{day(o.order_date)}</td>
                        <td>{o.status}{o.paid ? ' (paid)' : ''}</td><td>{cur(o.total, o.currency)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </div>
        </>
      )}
    </div>
  );
}
