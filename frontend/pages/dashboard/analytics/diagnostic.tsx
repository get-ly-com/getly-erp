import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AddToPlan from '@/components/AddToPlan';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Card, Stat } from '@/components/PlanningKit';
import { SkeletonStats } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Cash and Profit Diagnostic (migration 1107): the cash stuck in late customers, early supplier payments and slow
// stock, the profit lost to credit notes and write-offs, customer risk, and a 100-day plan. Fixed rules on the
// company's own books; every figure says how it was worked out. No AI, no outside data.

type Finding = { key: string; area: 'Cash' | 'Profit' | 'Risk'; title: string; money: number; kind: 'cash' | 'profit' | 'risk'; detail: string; actions: string[]; list?: Record<string, any>[] };
type Diagnostic = {
  base: string; as_of: string; enough_data: boolean;
  headline: { cash: number; profit: number; at_risk: number };
  metrics: Record<string, number | null>;
  ageing: { current: number; d1_30: number; d31_60: number; d61_90: number; d90_plus: number };
  findings: Finding[]; plan: { step: string; finding: string; by_day: number }[];
};

const FRAMEWORK: Record<string, [string, string]> = {
  late_customers: ['KPI tree', 'kpi_tree'], very_late: ['Root cause analysis', 'rca'], early_bills: ['Value chain', 'value_chain'],
  slow_stock: ['BCG matrix', 'bcg'], profit_leak: ['Root cause analysis', 'rca'], concentration: ['GE-McKinsey nine-box', 'ge_nine_box']
};
const MEASURE: Record<string, { metric: 'ar_overdue' | 'top_customer_share_pct'; direction: 'down'; target?: number }> = {
  late_customers: { metric: 'ar_overdue', direction: 'down' }, very_late: { metric: 'ar_overdue', direction: 'down' },
  concentration: { metric: 'top_customer_share_pct', direction: 'down', target: 25 }
};
const days = (v: number | null | undefined) => (v === null || v === undefined ? '—' : `${v} days`);

export default function DiagnosticPage() {
  return <AppShell><Diagnostic /></AppShell>;
}

function Diagnostic() {
  const account = useAccount();
  const [data, setData] = useState<Diagnostic | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    try { setData(await rpc<Diagnostic>('analytics', 'cash_diagnostic')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  return (
    <div className="stack">
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Cash and profit diagnostic</h1>
          <p className="muted">Where cash is stuck and profit leaks in your business, with the money at stake and a 100-day plan. Worked out from your own books.</p>
        </div>
        {data?.enough_data && <button type="button" className="no-print" onClick={() => window.print()}>Print or save as PDF</button>}
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!data && !error && <SkeletonStats />}
      {data && !data.enough_data && (
        <EmptyState icon="insights" title="Not enough sales yet" line="The diagnostic needs at least one sent or paid invoice from the last 12 months." />
      )}
      {data?.enough_data && <Report d={data} />}
    </div>
  );
}

function Report({ d }: { d: Diagnostic }) {
  const m = d.metrics;
  const cur = (v: number | null | undefined) => money(v ?? 0, d.base);
  const ageing: [string, number][] = [['Not yet due', d.ageing.current], ['1–30 days late', d.ageing.d1_30], ['31–60 days late', d.ageing.d31_60], ['61–90 days late', d.ageing.d61_90], ['Over 90 days late', d.ageing.d90_plus]];
  const owed = ageing.reduce((s, [, v]) => s + Number(v || 0), 0) || 1;
  // Steps that bring money in come first; steps that only lower a risk follow (stable within each group)
  const riskTitles = new Set(d.findings.filter((f) => f.kind === 'risk' && f.key === 'concentration').map((f) => f.title));
  const plan = [...d.plan.filter((s) => !riskTitles.has(s.finding)), ...d.plan.filter((s) => riskTitles.has(s.finding))];

  return (
    <>
      <div className="stats">
        <Stat label="Cash you can free up" value={cur(d.headline.cash)} tone={d.headline.cash > 0 ? 'warn' : 'good'} note="Past-due invoices, early bill payments and half the value of slow stock" />
        <Stat label="Profit lost, last 12 months" value={cur(d.headline.profit)} tone={d.headline.profit > 0 ? 'bad' : 'good'} note="Credit notes and write-offs" />
        <Stat label="Over 90 days late" value={cur(d.headline.at_risk)} tone={d.headline.at_risk > 0 ? 'bad' : 'good'} note="Most at risk of never being paid" />
        <Stat label="Cash cycle" value={days(m.cash_cycle)} note="Days to get paid + days stock sits − days you take to pay" />
      </div>

      {d.findings.length === 0
        ? <EmptyState icon="check_circle" tone="done" title="No cash or profit leaks found" line="Nothing is past due, no stock is idle and no profit was given back in the last 12 months." />
        : d.findings.map((f, i) => (
          <Card key={f.key} title={`${i + 1}. ${f.title}`} aside={<strong>{cur(f.money)}</strong>}>
            <p className="muted small">{f.kind === 'risk' ? `${f.area} · money at risk, not a saving` : f.area}</p>
            <p>{f.detail}</p>
            {f.list && f.list.length > 0 && (
              <table className="table">
                <tbody>
                  {f.list.map((row, n) => (
                    <tr key={n}>
                      <td>{row.customer || row.item}</td>
                      <td style={{ textAlign: 'right' }}>{cur(row.overdue ?? row.value)}</td>
                      <td className="muted small">{row.oldest_days !== undefined ? `${row.invoices} invoice${row.invoices === 1 ? '' : 's'}, oldest ${row.oldest_days} days late` : 'no sale in 180 days'}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
            <ul>{f.actions.map((a) => <li key={a}>{a}</li>)}</ul>
            <AddToPlan item={{ report: 'diagnostic', fkey: f.key, title: f.title, why: f.detail, steps: f.actions, impact: f.kind === 'risk' ? null : f.money, link: '/dashboard/analytics/diagnostic', ...MEASURE[f.key] }} />
            {FRAMEWORK[f.key] && <p className="small no-print">Dig deeper: <Link href={`/dashboard/analytics/toolkit?f=${FRAMEWORK[f.key][1]}`}>{FRAMEWORK[f.key][0]}</Link></p>}
          </Card>
        ))}

      <Card title="Who owes you, by how late">
        <table className="table">
          <tbody>
            {ageing.map(([label, v]) => (
              <tr key={label}><td>{label}</td><td style={{ textAlign: 'right' }}>{cur(v)}</td><td className="muted small" style={{ width: 80, textAlign: 'right' }}>{Math.round(Number(v || 0) / owed * 100)}%</td></tr>
            ))}
          </tbody>
        </table>
      </Card>

      <Card title="The numbers behind it" aside={<span className="muted small">As of {d.as_of}, in {d.base}</span>}>
        <table className="table">
          <tbody>
            <tr><td>Sales, last 12 months</td><td style={{ textAlign: 'right' }}>{cur(m.sales_12m)}</td></tr>
            <tr><td>Owed to you</td><td style={{ textAlign: 'right' }}>{cur(m.owed_to_you)}</td></tr>
            <tr><td>Days to get paid (owed ÷ sales × 365)</td><td style={{ textAlign: 'right' }}>{days(m.dso)}</td></tr>
            <tr><td>Your usual customer terms</td><td style={{ textAlign: 'right' }}>{days(m.terms)}</td></tr>
            <tr><td>Purchases, last 12 months</td><td style={{ textAlign: 'right' }}>{cur(m.purchases_12m)}</td></tr>
            <tr><td>You owe suppliers</td><td style={{ textAlign: 'right' }}>{cur(m.owed_by_you)}</td></tr>
            <tr><td>Days you take to pay suppliers</td><td style={{ textAlign: 'right' }}>{days(m.dpo)}</td></tr>
            <tr><td>Stock on hand</td><td style={{ textAlign: 'right' }}>{cur(m.stock)}</td></tr>
            <tr><td>Days stock sits (stock ÷ purchases × 365)</td><td style={{ textAlign: 'right' }}>{days(m.dio)}</td></tr>
            <tr><td>Biggest customer / top five share of sales</td><td style={{ textAlign: 'right' }}>{m.top_customer_share ?? '—'}% / {m.top5_share ?? '—'}%</td></tr>
          </tbody>
        </table>
      </Card>

      {d.plan.length > 0 && (
        <Card title="100-day plan" aside={<span className="muted small">Money to bring in first, then risks</span>}>
          <table className="table">
            <thead><tr><th>By day</th><th>Step</th><th>For</th></tr></thead>
            <tbody>
              {plan.map((s, n) => <tr key={n}><td>{s.by_day}</td><td>{s.step}</td><td className="muted small">{s.finding}</td></tr>)}
              <tr><td>100</td><td>Run this diagnostic again and compare the cash figure</td><td className="muted small">Check the result</td></tr>
            </tbody>
          </table>
        </Card>
      )}
    </>
  );
}
