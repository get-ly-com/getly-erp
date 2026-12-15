import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AddToPlan from '@/components/AddToPlan';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Card, Stat } from '@/components/PlanningKit';
import { SkeletonStats } from '@/components/Skeleton';
import PriceAutopilot from '@/components/PriceAutopilot';
import PriceFit from '@/components/PriceFit';
import PriceElasticity from '@/components/PriceElasticity';
import SuggestedPrices from '@/components/SuggestedPrices';
import SegmentPrices from '@/components/SegmentPrices';
import PriceConsistency from '@/components/PriceConsistency';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import PriceOverrideWatch from '@/components/PriceOverrideWatch';
import BelowCostSales from '@/components/BelowCostSales';

// Pricing leakage (migration 1110): money given away on price in the last 12 months. Discounts off list price,
// items sold below cost, and services sold below their usual price, counted so no amount appears twice.
// Fixed rules on the company's own invoices; no AI.

type Row = Record<string, any>;
type Finding = { key: 'discount' | 'below_cost' | 'spread'; title: string; money: number; how: string; actions: string[]; list?: Row[]; by_item?: Row[]; by_customer?: Row[] };
type Result = {
  base: string; as_of: string; enough_data: boolean;
  totals: { sales: number; leakage: number; leakage_pct: number | null; lines: number; priced_lines: number };
  findings: Finding[]; review: { thin_margin: { item: string; list: number; cost: number; margin_pct: number }[] };
};

export default function PricingPage() {
  return <AppShell><Pricing /></AppShell>;
}

function Pricing() {
  const account = useAccount();
  const [data, setData] = useState<Result | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    try { setData(await rpc<Result>('analytics', 'pricing_leakage')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  return (
    <div className="stack">
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Pricing leakage</h1>
          <p className="muted">Money given away on price: discounts off list, sales below cost, and customers paying less than the usual rate. Last 12 months.</p>
        </div>
        {data?.enough_data && <button type="button" className="no-print" onClick={() => window.print()}>Print or save as PDF</button>}
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!data && !error && <SkeletonStats />}
      {data && !data.enough_data && <EmptyState icon="sell" title="No sales in the last 12 months" line="Pricing leakage reads the lines on your sent and paid invoices." />}
      {data?.enough_data && <Report d={data} />}
      {account?.tenantId && <PriceOverrideWatch tenant={account.tenantId} />}
      {account?.tenantId && <BelowCostSales tenant={account.tenantId} />}
      {account?.tenantId && <SuggestedPrices canApply={!!account?.isManager} />}
      {account?.tenantId && <PriceAutopilot />}
      {account?.tenantId && <PriceFit />}
      {account?.tenantId && <PriceElasticity />}
      {account?.tenantId && <SegmentPrices canApply={!!account?.isManager} />}
      {account?.tenantId && <PriceConsistency />}
    </div>
  );
}

function Table({ head, rows }: { head: string[]; rows: (string | number)[][] }) {
  return (
    <div style={{ overflowX: 'auto' }}>
      <table className="table">
        <thead><tr>{head.map((h, i) => <th key={h} style={i > 0 ? { textAlign: 'right' } : undefined}>{h}</th>)}</tr></thead>
        <tbody>{rows.map((r, n) => <tr key={n}>{r.map((c, i) => <td key={i} style={i > 0 ? { textAlign: 'right', whiteSpace: 'nowrap' } : undefined}>{c}</td>)}</tr>)}</tbody>
      </table>
    </div>
  );
}

function Report({ d }: { d: Result }) {
  const cur = (v: number | null | undefined) => money(v ?? 0, d.base, 2);
  const t = d.totals;
  const priced = t.lines > 0 ? Math.round(t.priced_lines / t.lines * 100) : 0;
  const found = d.findings.filter((f) => f.money > 0);
  const clear = d.findings.filter((f) => f.money <= 0);

  return (
    <>
      <div className="stats">
        <Stat label="Given away on price" value={cur(t.leakage)} tone={t.leakage > 0 ? 'warn' : 'good'} note={t.leakage > 0 ? `${t.leakage_pct ?? 0}% of ${money(t.sales, d.base)} sales` : 'Nothing found this year'} />
        {d.findings.map((f) => <Stat key={f.key} label={f.title} value={cur(f.money)} tone={f.money > 0 ? (f.key === 'below_cost' ? 'bad' : 'warn') : undefined} />)}
      </div>
      {priced < 50 && (
        <p className="muted small">Only {priced}% of invoice lines are stock items with a list price. Put your main products and services in the item list with a price, and this report can check every sale.</p>
      )}

      {found.map((f, i) => (
        <Card key={f.key} title={`${i + 1}. ${f.title}`} aside={<strong>{cur(f.money)}</strong>}>
          <p className="muted small">{f.how}</p>
          {f.key === 'discount' && (
            <>
              {(f.by_item || []).length > 0 && <Table head={['Item', 'List price', 'Average sold at', 'Off list', 'Given away']}
                rows={(f.by_item || []).map((r) => [r.item, cur(r.list), cur(r.avg_sold), `${r.off_pct}%`, cur(r.given)])} />}
              {(f.by_customer || []).length > 0 && <Table head={['Customer', 'Lines', 'Average off list', 'Given away']}
                rows={(f.by_customer || []).map((r) => [r.customer, r.lines, `${r.off_pct ?? 0}%`, cur(r.given)])} />}
            </>
          )}
          {f.key === 'below_cost' && <Table head={['Item', 'Customer', 'Invoice', 'Cost', 'Sold at', 'Lost']}
            rows={(f.list || []).map((r) => [r.item, r.customer, r.invoice, cur(r.cost), cur(r.sold), cur(r.lost)])} />}
          {f.key === 'spread' && <Table head={['Line', 'Customer', 'Invoice', 'Usual price', 'Charged', 'Given away']}
            rows={(f.list || []).map((r) => [r.line, r.customer, r.invoice, cur(r.usual), cur(r.charged), cur(r.given)])} />}
          <ul>{f.actions.map((a) => <li key={a}>{a}</li>)}</ul>
          <AddToPlan item={{ report: 'pricing', fkey: f.key, title: f.title, why: f.how, steps: f.actions, impact: f.money, link: '/dashboard/analytics/pricing' }} />
        </Card>
      ))}
      {clear.length > 0 && (
        <Card title="Checked and clear">
          <ul className="small">{clear.map((f) => <li key={f.key}>{f.title}: nothing found. <span className="muted">{f.how}</span></li>)}</ul>
        </Card>
      )}

      {d.review.thin_margin.length > 0 && (
        <Card title="List prices too close to cost" aside={<span className="muted small">No money claimed</span>}>
          <p className="small">These items earn under 10% over what they cost you, even at full list price. Costs may have risen since the price was set.</p>
          <Table head={['Item', 'Cost', 'List price', 'Margin']} rows={d.review.thin_margin.map((r) => [r.item, cur(r.cost), cur(r.list), `${r.margin_pct}%`])} />
        </Card>
      )}

      <p className="muted small">As of {d.as_of}, in {d.base}. List prices and costs come from your item list; a wrong cost or list price changes these figures.
        {' '}<Link href="/dashboard/analytics/customer-profit" className="no-print">Profit by customer</Link> · <Link href="/dashboard/analytics/cost-cut" className="no-print">Cost cut plan</Link></p>
    </>
  );
}
