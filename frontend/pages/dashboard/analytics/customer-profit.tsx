import Link from 'next/link';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import AddToPlan from '@/components/AddToPlan';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import CustomerPriceErosion from '@/components/CustomerPriceErosion';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Card, Stat } from '@/components/PlanningKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import SmallOrderCostCard from '@/components/SmallOrderCostCard';
import ServiceCostCard from '@/components/ServiceCostCard';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Profit by customer (migration 1108): sales before tax, less the stock cost booked against each customer's invoices,
// a share of the year's other bills and payroll, credit notes, write-offs and the cost of waiting for late payment.
// Fixed rules on the company's own books; no AI.

type Group = 'protect' | 'fix' | 'grow' | 'review';
type Row = {
  customer: string; invoices: number; sales: number; cogs: number; shared: number; credits: number; writeoffs: number; waiting: number;
  profit: number; margin: number | null; avg_days_late: number; late_now: boolean; cost_known_pct: number; share: number; group: Group;
};
type Result = {
  base: string; as_of: string; rate: number; customers: Row[]; groups: Record<Group, string>;
  totals: { customers?: number; sales?: number; cogs?: number; shared?: number; credits?: number; writeoffs?: number; waiting?: number; profit?: number; margin?: number; cost_known_pct?: number; losing?: number; losing_amount?: number };
};

const GROUPS: { key: Group; name: string }[] = [
  { key: 'protect', name: 'Protect' }, { key: 'fix', name: 'Fix' }, { key: 'grow', name: 'Grow' }, { key: 'review', name: 'Review' }
];
const RATES = [0, 8, 12, 18, 25];

export default function CustomerProfitPage() {
  return <AppShell><CustomerProfit /></AppShell>;
}

function CustomerProfit() {
  const account = useAccount();
  const [data, setData] = useState<Result | null>(null);
  const [error, setError] = useState('');
  const [rate, setRate] = useState(12);
  const [group, setGroup] = useState<Group | 'all'>('all');
  const [sort, setSort] = useState<'profit' | 'margin' | 'sales'>('profit');

  const [query, setQuery] = useState('');
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  const recalc = useRef(false); // set when the person changes the cost of money, so the status line says it was recalculated

  const load = useCallback(async (r: number) => {
    setBusy(true);
    try {
      setData(await rpc<Result>('analytics', 'customer_profit', { p_rate: r })); setError('');
      if (recalc.current) setNotice(`Recalculated at ${r}% a year`);
    } catch (err: any) { setError(err.message); setNotice(''); } finally { setBusy(false); recalc.current = false; }
  }, []);
  const changeRate = (r: number) => { recalc.current = true; setNotice(''); setRate(r); };
  useEffect(() => { if (account?.tenantId) load(rate); }, [account?.tenantId, load, rate]);

  const rows = useMemo(() => {
    const q = query.trim().toLowerCase();
    const list = (data?.customers || []).filter((r) => (group === 'all' || r.group === group) && (!q || r.customer.toLowerCase().includes(q)));
    return [...list].sort((a, b) => sort === 'margin' ? (a.margin ?? 0) - (b.margin ?? 0) : sort === 'sales' ? b.sales - a.sales : a.profit - b.profit);
  }, [data, group, sort, query]);

  return (
    <div className="stack">
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Profit by customer</h1>
          <p className="muted">Which customers make you money and which cost you money, once cost of goods, a share of overheads and staff, credit notes and slow payment are counted. Last 12 months.</p>
        </div>
        <div className="row no-print">
          <span className="muted small" role="status" aria-live="polite">{busy && data ? 'Recalculating…' : notice}</span>
          {data && data.customers.length > 0 && <button type="button" onClick={() => window.print()}>Print or save as PDF</button>}
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={() => load(rate)} />}
      {!data && !error && <div role="status" aria-label="Loading profit by customer"><SkeletonStats /><SkeletonTable rows={6} columns={6} /></div>}
      {data && data.customers.length === 0 && <EmptyState icon="insights" title="No sales in the last 12 months" line="Profit by customer needs sent or paid invoices from the last 12 months." />}
      {account?.tenantId && <SmallOrderCostCard tenant={account.tenantId} />}
      {data && data.customers.length > 0 && <Report d={data} rows={rows} rate={rate} setRate={changeRate} group={group} setGroup={setGroup} sort={sort} setSort={setSort} query={query} setQuery={setQuery} />}
      <CustomerPriceErosion />
    </div>
  );
}

function Report({ d, rows, rate, setRate, group, setGroup, sort, setSort, query, setQuery }: {
  d: Result; rows: Row[]; rate: number; setRate: (n: number) => void; group: Group | 'all'; setGroup: (g: Group | 'all') => void;
  sort: 'profit' | 'margin' | 'sales'; setSort: (s: 'profit' | 'margin' | 'sales') => void; query: string; setQuery: (q: string) => void;
}) {
  const t = d.totals;
  const cur = (v: number | null | undefined) => money(v ?? 0, d.base);
  const noCosts = Number(t.shared || 0) === 0 && Number(t.cost_known_pct || 0) < 50;
  const counts = GROUPS.reduce((acc, g) => ({ ...acc, [g.key]: d.customers.filter((r) => r.group === g.key) }), {} as Record<Group, Row[]>);
  const losers = d.customers.filter((r) => r.profit < 0).sort((a, b) => a.profit - b.profit).slice(0, 5);

  return (
    <>
      {noCosts && (
        <div className="card" role="note">
          <strong>Costs are missing, so these margins are too high.</strong>
          <p className="muted small">Only {t.cost_known_pct ?? 0}% of sales have a known stock cost, and there are no bills or pay runs in the last 12 months to share out. Record bills and run payroll in ErpJoy (or <Link href="/dashboard/accounting/bills">add last year&apos;s bills</Link>) and this report fills in.</p>
        </div>
      )}
      <div className="stats">
        <Stat label="Profit after customer costs" value={cur(t.profit)} note={`${t.margin ?? 0}% of ${cur(t.sales)} sales`} tone={(t.profit ?? 0) < 0 ? 'bad' : undefined} />
        <Stat label="Customers losing you money" value={(t.losing ?? 0).toLocaleString()} tone={(t.losing ?? 0) > 0 ? 'bad' : 'good'} note={(t.losing ?? 0) > 0 ? `${cur(t.losing_amount)} lost on them` : 'None'} />
        <Stat label="Cost of waiting for payment" value={cur(t.waiting)} note={`Cash tied up past due dates, at ${d.rate}% a year`} />
        <Stat label="Cost known exactly" value={`${t.cost_known_pct ?? 0}%`} note="Of sales with a booked stock cost; the rest carry a shared cost" tone={(t.cost_known_pct ?? 0) < 50 ? 'warn' : undefined} />
      </div>

      {!noCosts && <div className="stats">
        {GROUPS.map((g) => (
          <button key={g.key} type="button" className="card" style={{ textAlign: 'left', cursor: 'pointer', outline: group === g.key ? '2px solid var(--accent)' : undefined }}
            aria-pressed={group === g.key} onClick={() => setGroup(group === g.key ? 'all' : g.key)}>
            <span className="stat-label">{g.name} · {counts[g.key].length.toLocaleString()}</span>
            <span className="stat-value">{cur(counts[g.key].reduce((s, r) => s + r.profit, 0))}</span>
            <span className="muted small">{d.groups[g.key]}</span>
          </button>
        ))}
      </div>}

      {losers.length > 0 && (
        <Card title="Start here: customers who cost you money">
          <ul>
            {losers.map((r) => (
              <li key={r.customer}>
                <strong>{r.customer}</strong>: {cur(r.profit)} on {cur(r.sales)} of sales.{' '}
                {r.credits + r.writeoffs > r.sales * 0.1 ? 'Credit notes and write-offs are the main cause.' : r.waiting > r.sales * 0.02 ? `They pay ${r.avg_days_late} days late on average.` : 'Prices do not cover the cost of serving them.'}
              </li>
            ))}
          </ul>
          <AddToPlan item={{ report: 'customer_profit', fkey: 'losing_customers', title: 'Fix or reprice the customers who cost us money', why: `${t.losing ?? 0} customers lost ${cur(t.losing_amount)} in the last 12 months.`, steps: losers.map((r) => `${r.customer}: review price, terms and cost to serve`), impact: t.losing_amount ?? null, link: '/dashboard/analytics/customer-profit' }} />
        </Card>
      )}

      <Card title={group === 'all' ? 'Every customer' : `${GROUPS.find((g) => g.key === group)?.name} customers`}
        aside={(
          <span className="row no-print">
            <input type="search" className="small" aria-label="Find a customer" placeholder="Find a customer" value={query} onChange={(e) => setQuery(e.target.value)} />
            <label className="small">Sort{' '}
              <select value={sort} onChange={(e) => setSort(e.target.value as any)}>
                <option value="profit">Least profit first</option><option value="margin">Lowest margin first</option><option value="sales">Biggest sales first</option>
              </select>
            </label>
            <label className="small">Cost of money{' '}
              <select value={rate} onChange={(e) => setRate(Number(e.target.value))}>
                {RATES.map((r) => <option key={r} value={r}>{r}% a year</option>)}
              </select>
            </label>
          </span>
        )}>
        {rows.length === 0 ? (
          <EmptyState compact icon="search_off" title="No customers match"
            line={query ? `Nothing matches "${query}"${group === 'all' ? '' : ' in this group'}.` : 'No customers in this group.'}
            action={{ label: 'Show every customer', onClick: () => { setQuery(''); setGroup('all'); } }} />
        ) : (
        <div className="table-wrap">
          <table className="table">
            <thead>
              <tr>
                <th>Customer</th><th className="num">Sales</th><th className="num">Cost of goods</th>
                <th className="num">Shared cost</th><th className="num">Credits and write-offs</th>
                <th className="num">Waiting</th><th className="num">Profit</th><th className="num">Margin</th><th>Group</th>
              </tr>
            </thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.customer}>
                  <td>{r.customer}<div className="muted small">{r.invoices.toLocaleString()} invoice{r.invoices === 1 ? '' : 's'} · {r.share}% of sales{r.avg_days_late > 0 ? ` · pays ${r.avg_days_late} days late` : ''}</div></td>
                  <td className="num">{cur(r.sales)}</td>
                  <td className="num">{cur(r.cogs)}</td>
                  <td className="num">{cur(r.shared)}</td>
                  <td className="num">{cur(r.credits + r.writeoffs)}</td>
                  <td className="num">{cur(r.waiting)}</td>
                  <td className="num" style={{ fontWeight: 600, color: r.profit < 0 ? 'var(--bad)' : undefined }}>{cur(r.profit)}</td>
                  <td className="num">{r.margin === null ? '—' : `${r.margin}%`}</td>
                  <td>{GROUPS.find((g) => g.key === r.group)?.name}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        )}
      </Card>

      <ServiceCostCard />

      <Card title="How this is worked out" aside={<span className="muted small">As of {d.as_of}, in {d.base}</span>}>
        <ul className="small">
          <li><strong>Sales</strong>: invoices sent or paid in the last 12 months, before tax.</li>
          <li><strong>Cost of goods</strong>: the stock cost booked when each invoice was raised, or quantity × average cost if none was booked.</li>
          <li><strong>Shared cost</strong>: sales with no stock cost carry a share of the year&apos;s bills and payroll (less stock cost already counted), in proportion to sales. It is an estimate: {t.cost_known_pct ?? 0}% of sales have an exact cost.</li>
          <li><strong>Waiting</strong>: each invoice × days paid (or still unpaid) after its due date × {d.rate}% a year.</li>
          <li><strong>Groups</strong>: &quot;big&quot; customers make up the first 80% of sales; margin is compared with your average of {t.margin ?? 0}%.</li>
        </ul>
        <p className="small no-print">Dig deeper: <Link href="/dashboard/analytics/toolkit?f=ge_nine_box">GE-McKinsey nine-box</Link> · <Link href="/dashboard/analytics/diagnostic">Cash and profit diagnostic</Link></p>
      </Card>
    </>
  );
}
