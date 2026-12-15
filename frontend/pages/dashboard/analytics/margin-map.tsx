import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell from '@/components/AppShell';
import DiscountDoctor from '@/components/DiscountDoctor';
import ErrorNotice from '@/components/ErrorNotice';
import RepMargin from '@/components/RepMargin';
import SalesMixShift from '@/components/SalesMixShift';
import { SkeletonTable } from '@/components/Skeleton';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// True Margin Map (migration 5342): profit per branch after every cost booked to it, the customers who earn and lose
// you money, and links to profit per product and per job.

export default function MarginMap() {
  return <AppShell><MarginMapApp /></AppShell>;
}

type Branch = { cost_center_id: string | null; name: string; income: number; direct_cost: number; gross_profit: number; overheads: number; profit: number; margin_pct: number | null; assigned: boolean };
type Cust = { customer: string; sales: number; profit: number; margin: number; group: string };
type Map = {
  from: string; to: string; currency: string; branches: Branch[]; branch_count: number; unassigned_income: number; total_income: number; total_profit: number;
  customers: { totals: { sales: number; profit: number; margin: number; customers: number; losing: number; losing_amount: number }; top: Cust[]; losing: Cust[] } | null;
};

const PERIODS = [{ label: 'Last 12 months', days: 365 }, { label: 'Last 6 months', days: 182 }, { label: 'Last 90 days', days: 90 }];
const iso = (d: Date) => d.toISOString().slice(0, 10);

function MarginMapApp() {
  const [days, setDays] = useState(365);
  const [m, setM] = useState<Map | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    setM(null);
    try {
      const to = new Date();
      setM(await rpc<Map>('analytics', 'margin_map', { p_from: iso(new Date(to.getTime() - days * 86400000)), p_to: iso(to) }));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [days]);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head"><div>
      <h1>Margin map</h1>
      <p className="muted">Where you really make money: each branch after every cost booked to it, the customers who earn the most and the ones you lose money on, and links to profit per product and per job.</p>
    </div></div>
  );
  if (error) return <div className="stack"><AnalyticsNav />{head}<ErrorNotice title="The margin map didn’t load" message={error} onRetry={load} /></div>;
  if (!m) return <div className="stack"><AnalyticsNav />{head}<SkeletonTable rows={5} columns={6} /></div>;

  const branches = m.branches.filter((b) => b.income !== 0 || b.profit !== 0);
  const c = m.customers;
  return (
    <div className="stack">
      <AnalyticsNav />
      {head}
      <label>Period{' '}
        <select value={days} onChange={(e) => setDays(Number(e.target.value))}>{PERIODS.map((p) => <option key={p.days} value={p.days}>{p.label}</option>)}</select>
      </label>

      <section className="card stack">
        <h2 style={{ margin: 0 }}>By branch or department</h2>
        <p className="muted" style={{ margin: 0 }}>
          Profit is income minus cost of sales and every other cost booked to that branch. {m.branch_count === 0
            ? 'Nothing is booked to a branch yet: give invoices, bills and expenses a cost centre to see each branch.'
            : m.unassigned_income > 0 ? `${money(m.unassigned_income)} of income isn’t booked to any branch yet.` : ''}
        </p>
        <div className="table-wrap"><table>
          <thead><tr><th>Branch</th><th>Income</th><th>Cost of sales</th><th>Other costs</th><th>Profit</th><th>Margin</th></tr></thead>
          <tbody>{branches.map((b) => (
            <tr key={b.cost_center_id || 'none'}>
              <td>{b.assigned ? b.name : <span className="muted">{b.name}</span>}</td>
              <td>{money(b.income)}</td><td>{money(b.direct_cost)}</td><td>{money(b.overheads)}</td>
              <td style={{ color: b.profit < 0 ? 'var(--danger, #b42318)' : undefined, fontWeight: 600 }}>{money(b.profit)}</td>
              <td>{b.margin_pct == null ? '—' : `${b.margin_pct}%`}</td>
            </tr>))}</tbody>
        </table></div>
      </section>

      {c && (
        <section className="card stack">
          <h2 style={{ margin: 0 }}>By customer</h2>
          <p className="muted" style={{ margin: 0 }}>
            {c.totals.customers} customers, {c.totals.margin}% average margin after their share of running costs.
            {c.totals.losing > 0 ? ` ${c.totals.losing} lose you money (${money(c.totals.losing_amount)}).` : ' None lose you money.'}
            {' '}<Link href="/dashboard/analytics/customer-profit">See every customer</Link>
          </p>
          <div className="row" style={{ gap: 16, flexWrap: 'wrap', alignItems: 'flex-start' }}>
            <div style={{ flex: 1, minWidth: 260 }}>
              <strong>Earn you the most</strong>
              <ul>{c.top.map((x) => <li key={x.customer}>{x.customer}: {money(x.profit)} ({x.margin}%)</li>)}</ul>
            </div>
            {c.losing.length > 0 && (
              <div style={{ flex: 1, minWidth: 260 }}>
                <strong style={{ color: 'var(--danger, #b42318)' }}>Lose you money</strong>
                <ul>{c.losing.map((x) => <li key={x.customer}>{x.customer}: {money(x.profit)}</li>)}</ul>
              </div>
            )}
          </div>
        </section>
      )}

      <DiscountDoctor />
      <RepMargin />
      <SalesMixShift />

      <section className="card row" style={{ gap: 12, flexWrap: 'wrap' }}>
        <Link className="button" href="/dashboard/inventory/profit">Profit per product</Link>
        <Link className="button" href="/dashboard/projects/job-cost">Profit per job</Link>
        <Link className="button" href="/dashboard/analytics/customer-profit">Profit per customer</Link>
      </section>
    </div>
  );
}
