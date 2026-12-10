import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AddToPlan from '@/components/AddToPlan';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import { FilterPills, SortTh, useSort } from '@/components/AccountingKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Card, Stat } from '@/components/PlanningKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Growth plan (migration 1112): sales trend, what moved sales between the earlier and the last 6 months (new, more,
// less, lost customers), product lines to grow, keep, fix or review, the market facts the owner entered, three
// horizons and actions. Fixed rules on the company's own invoices; no AI.

type Move = 'grow' | 'keep' | 'fix' | 'review' | 'new' | 'one_off';
type Line = { line: string; recent: number; earlier: number; growth: number | null; customers: number; share: number | null; move: Move };
type Result = {
  base: string; as_of: string; enough_data: boolean;
  totals: { recent: number; earlier: number; sales_12m: number; growth_pct: number | null; customers: number; retention_pct: number | null; new_customers: number; lost_customers: number };
  months: { month: string; sales: number }[];
  bridge: { earlier: number; new: number; up: number; down: number; lost: number; recent: number };
  lost: { customer: string; earlier: number; last_invoice: string }[];
  lines: Line[];
  market: { size: number | null; growth_pct: number | null; customers: number | null; share_pct: number | null; customer_reach_pct: number | null };
  horizons: { h1: string[]; h2: string[]; h3: string[] };
  actions: { step: string; money: number | null }[];
};

const MOVES: Record<Move, string> = { grow: 'Grow', keep: 'Keep', fix: 'Fix', review: 'Review', new: 'New', one_off: 'One-off' };

export default function GrowthPage() {
  return <AppShell><Growth /></AppShell>;
}

function Growth() {
  const account = useAccount();
  const [data, setData] = useState<Result | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  // manual = the Refresh button or Try again; the status line then says when the figures were worked out
  const load = useCallback(async (manual = false) => {
    setBusy(true);
    try {
      setData(await rpc<Result>('analytics', 'growth_plan')); setError('');
      if (manual) setNotice(`Updated at ${new Date().toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}`);
    } catch (err: any) { setError(err.message); setNotice(''); } finally { setBusy(false); }
  }, []);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  return (
    <div className="stack">
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Growth plan</h1>
          <p className="muted">Where your sales growth comes from, which lines to push or fix, and what to do next. The last 6 months against the 6 before.</p>
        </div>
        <div className="row no-print">
          <span className="muted small" role="status" aria-live="polite">{busy && data ? 'Refreshing…' : notice}</span>
          {data && <button type="button" disabled={busy} onClick={() => load(true)}>Refresh</button>}
          {data?.enough_data && <button type="button" onClick={() => window.print()}>Print or save as PDF</button>}
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={() => load(true)} />}
      {!data && !error && <div role="status" aria-label="Loading the growth plan"><SkeletonStats /><SkeletonTable rows={5} /></div>}
      {data && !data.enough_data && <EmptyState icon="trending_up" title="No sales in the last 12 months" line="The growth plan reads your sent and paid invoices." />}
      {data?.enough_data && <Report d={data} />}
    </div>
  );
}

function Report({ d }: { d: Result }) {
  const t = d.totals;
  const cur = (v: number | null | undefined) => money(v ?? 0, d.base);
  const signed = (v: number) => `${v > 0 ? '+' : v < 0 ? '−' : ''}${money(Math.abs(v), d.base)}`;
  const top = Math.max(...d.months.map((m) => m.sales), 1);
  const noHistory = t.earlier <= 0;
  const m = d.market;

  return (
    <>
      <div className="stats">
        <Stat label="Sales, last 6 months" value={cur(t.recent)} note={noHistory ? 'No sales in the 6 months before' : `${cur(t.earlier)} the 6 months before`} />
        <Stat label="Growth" value={t.growth_pct === null ? '—' : `${t.growth_pct > 0 ? '+' : ''}${t.growth_pct}%`} tone={t.growth_pct === null ? undefined : t.growth_pct < 0 ? 'bad' : 'good'} />
        <Stat label="Customers kept" value={t.retention_pct === null ? '—' : `${t.retention_pct}%`} tone={t.retention_pct !== null && t.retention_pct < 70 ? 'warn' : undefined} note={`${t.lost_customers.toLocaleString()} stopped buying, ${t.new_customers.toLocaleString()} new`} />
        <Stat label="Customers buying" value={t.customers.toLocaleString()} note="In the last 6 months" />
      </div>
      {noHistory && <p className="muted small">Your sales history in ErpJoy starts within the last 6 months, so there is nothing earlier to compare with yet. Growth, kept customers and line moves fill in once you have more than 6 months of invoices (or import last year&apos;s).</p>}

      <Card title="Sales by month">
        <div style={{ display: 'flex', alignItems: 'flex-end', gap: 6, height: 140, padding: '8px 0' }} role="img" aria-label="Sales by month for the last 12 months">
          {d.months.map((mo) => (
            <div key={mo.month} style={{ flex: 1, display: 'flex', flexDirection: 'column', alignItems: 'center', gap: 4, height: '100%', justifyContent: 'flex-end' }} title={`${mo.month}: ${cur(mo.sales)}`}>
              <div style={{ width: '100%', height: `${Math.max(mo.sales / top * 100, mo.sales > 0 ? 2 : 0)}%`, background: 'var(--accent)', opacity: 0.55, borderRadius: 3 }} />
              <span className="muted" style={{ fontSize: 10 }}>{mo.month.slice(5)}</span>
            </div>
          ))}
        </div>
      </Card>

      {!noHistory && (
        <Card title="What moved your sales">
          <div className="table-wrap"><table className="table">
            <tbody>
              <tr><td>The 6 months before</td><td className="num">{cur(d.bridge.earlier)}</td></tr>
              <tr><td>New customers</td><td className="num">{signed(d.bridge.new)}</td></tr>
              <tr><td>Existing customers buying more</td><td className="num">{signed(d.bridge.up)}</td></tr>
              <tr><td>Existing customers buying less</td><td className="num">{signed(d.bridge.down)}</td></tr>
              <tr><td>Customers who stopped buying</td><td className="num">{signed(d.bridge.lost)}</td></tr>
              <tr><td><strong>The last 6 months</strong></td><td className="num"><strong>{cur(d.bridge.recent)}</strong></td></tr>
            </tbody>
          </table></div>
        </Card>
      )}

      {d.lost.length > 0 && (
        <Card title="Customers who stopped buying" aside={<span className="muted small">Biggest first</span>}>
          <div className="table-wrap"><table className="table">
            <tbody>{d.lost.map((c) => <tr key={c.customer}><td>{c.customer}</td><td className="muted small">last invoice {c.last_invoice}</td><td className="num">{cur(c.earlier)} before</td></tr>)}</tbody>
          </table></div>
        </Card>
      )}

      {d.lines.length > 0 && (
        <Card title="Product lines">
          <p className="muted small">Grow: up 10% or more. Keep: within 10%. Fix: down 10%+ and a big line. Review: down 10%+ and small. New: no sales in the 6 months before.</p>
          <LineTable lines={d.lines} cur={cur} />
        </Card>
      )}

      <Card title="Your market" aside={<Link href="/dashboard/analytics/ceo" className="small no-print">Edit market facts</Link>}>
        {m.size === null && m.customers === null && m.growth_pct === null
          ? <p className="muted small">Enter your market size, market growth and number of possible customers in the CEO view, and this shows your share and whether you are growing faster than the market.</p>
          : (
            <ul>
              {m.share_pct !== null && <li>Your last 12 months of sales are <strong>{m.share_pct}%</strong> of the {cur(m.size)} market you entered.</li>}
              {m.customer_reach_pct !== null && <li>You sold to <strong>{m.customer_reach_pct}%</strong> of the {m.customers} possible customers you entered.</li>}
              {m.growth_pct !== null && t.growth_pct !== null && <li>The market grows {m.growth_pct}% a year; your last 6 months were {t.growth_pct > 0 ? '+' : ''}{t.growth_pct}% on the 6 before. {t.growth_pct > m.growth_pct / 2 ? 'You are taking share.' : 'You are losing share.'}</li>}
            </ul>
          )}
      </Card>

      {(d.horizons.h1.length + d.horizons.h2.length + d.horizons.h3.length) > 0 && (
        <Card title="Three horizons" aside={<Link href="/dashboard/analytics/toolkit?f=three_horizons" className="small no-print">Open the board</Link>}>
          <div className="stats">
            {([['h1', 'Defend the core', 'Your biggest steady lines'], ['h2', 'Grow what is working', 'Lines growing fast'], ['h3', 'Build the next thing', 'New lines to prove']] as const).map(([k, name, note]) => (
              <div key={k} className="card"><span className="stat-label">{name}</span><span className="muted small">{note}</span>
                <ul className="small">{d.horizons[k].length ? d.horizons[k].map((x) => <li key={x}>{x}</li>) : <li className="muted">None yet</li>}</ul></div>
            ))}
          </div>
        </Card>
      )}

      {d.actions.length > 0 && (
        <Card title="What to do next" aside={<span className="muted small">Biggest money first</span>}>
          <ol>{d.actions.map((a) => <li key={a.step}>{a.step}{a.money !== null && <span className="muted small"> ({cur(a.money)})</span>}</li>)}</ol>
          <AddToPlan item={{ report: 'growth', fkey: 'growth_actions', title: 'Growth actions for the next 90 days', steps: d.actions.map((a) => a.step), link: '/dashboard/analytics/growth', days: 90, metric: 'revenue_growth_pct', direction: 'up', target: 10 }} />
        </Card>
      )}

      <p className="muted small">As of {d.as_of}, in {d.base}, sales before tax. <Link href="/dashboard/analytics/customer-profit" className="no-print">Profit by customer</Link> · <Link href="/dashboard/analytics/toolkit?f=bcg" className="no-print">BCG matrix</Link></p>
    </>
  );
}

type MoveFilter = Move | 'all';
const pctChange = (v: number | null) => (v === null ? '—' : `${v > 0 ? '+' : ''}${v}%`);

// Product lines, filterable by move (grow, keep, fix...) and sortable by any column
function LineTable({ lines, cur }: { lines: Line[]; cur: (v: number | null | undefined) => string }) {
  const [move, setMove] = useState<MoveFilter>('all');
  const shown = move === 'all' ? lines : lines.filter((l) => l.move === move);
  const { sorted, sort, toggle } = useSort<Line>(shown, (l, k) => l[k as keyof Line]);
  const present = (Object.keys(MOVES) as Move[]).filter((k) => lines.some((l) => l.move === k));
  const options = [{ id: 'all' as MoveFilter, label: 'All', count: lines.length }, ...present.map((k) => ({ id: k as MoveFilter, label: MOVES[k], count: lines.filter((l) => l.move === k).length }))];
  return (
    <>
      {present.length > 1 && <div className="no-print"><FilterPills<MoveFilter> label="Show lines by move" value={move} options={options} onChange={setMove} /></div>}
      <div className="table-wrap">
        <table className="table">
          <thead>
            <tr>
              <SortTh sortKey="line" sort={sort} onSort={toggle}>Line</SortTh>
              <SortTh sortKey="recent" sort={sort} onSort={toggle} numeric>Last 6 months</SortTh>
              <SortTh sortKey="earlier" sort={sort} onSort={toggle} numeric>6 months before</SortTh>
              <SortTh sortKey="growth" sort={sort} onSort={toggle} numeric>Change</SortTh>
              <SortTh sortKey="customers" sort={sort} onSort={toggle} numeric>Customers</SortTh>
              <SortTh sortKey="move" sort={sort} onSort={toggle}>Move</SortTh>
            </tr>
          </thead>
          <tbody>
            {sorted.map((l) => (
              <tr key={l.line}><td>{l.line}</td><td className="num">{cur(l.recent)}</td><td className="num">{cur(l.earlier)}</td>
                <td className="num">{pctChange(l.growth)}</td><td className="num">{l.customers.toLocaleString()}</td><td>{MOVES[l.move]}</td></tr>
            ))}
          </tbody>
        </table>
      </div>
    </>
  );
}
