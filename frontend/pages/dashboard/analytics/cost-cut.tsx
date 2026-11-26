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

// Cost cut plan (migration 1109): every supplier bill line and expense in the last 12 months by category and supplier,
// the savings the books prove (price rises, a dearer supplier for the same item, possible duplicate bills, late fees),
// and costs to review with no saving claimed. Fixed rules on the company's own books; no AI.

type Finding = { key: string; title: string; money: number; how: string; actions: string[]; list: Record<string, any>[] };
type Plan = {
  base: string; as_of: string; enough_data: boolean;
  totals: { spend: number; payroll: number; savings: number; savings_pct: number | null; suppliers: number; review_recurring: number };
  categories: { category: string; spend: number; share: number; suppliers: number }[];
  suppliers: { supplier: string; spend: number; share: number; bills: number }[];
  tail: { suppliers: number; spend: number; bills: number };
  findings: Finding[];
  review: { recurring: { supplier: string; months: number; yearly: number; monthly: number }[]; fragmented: { category: string; suppliers: number; spend: number; names: string[] }[] };
};

export default function CostCutPage() {
  return <AppShell><CostCut /></AppShell>;
}

function CostCut() {
  const account = useAccount();
  const [data, setData] = useState<Plan | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    try { setData(await rpc<Plan>('analytics', 'cost_cut_plan')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  return (
    <div className="stack">
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Cost cut plan</h1>
          <p className="muted">Where your money goes, the savings your own bills prove, and the costs worth a second look. Last 12 months.</p>
        </div>
        {data?.enough_data && <button type="button" className="no-print" onClick={() => window.print()}>Print or save as PDF</button>}
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!data && !error && <SkeletonStats />}
      {data && !data.enough_data && (
        <EmptyState icon="receipt_long" title="No supplier bills or expenses yet" line="The cost cut plan reads your supplier bills and expenses from the last 12 months."
          action={{ label: 'Add bills', href: '/dashboard/accounting/bills' }} />
      )}
      {data?.enough_data && <Report d={data} />}
    </div>
  );
}

const cell = (key: string, row: Record<string, any>, cur: (v: number) => string): [string, string, string] => {
  if (key === 'price_rise') return [row.item, `${row.supplier}: ${cur(row.lowest)} → ${cur(row.highest)} (+${row.rise_pct}%)`, cur(row.extra)];
  if (key === 'cheaper_source') return [row.item, `${row.cheapest_supplier} sells it for ${cur(row.cheapest_price)}`, cur(row.extra)];
  if (key === 'duplicates') return [row.supplier, `Bill ${row.bill} looks like ${row.looks_like}, ${row.days_apart} day${row.days_apart === 1 ? '' : 's'} apart`, cur(row.amount)];
  return [row.supplier, `${row.what} on ${row.date}`, cur(row.amount)];
};

function Report({ d }: { d: Plan }) {
  const cur = (v: number | null | undefined) => money(v ?? 0, d.base);
  const t = d.totals;
  const found = d.findings.filter((f) => f.money > 0);
  const clear = d.findings.filter((f) => f.money <= 0);

  return (
    <>
      <div className="stats">
        <Stat label="Savings your bills prove" value={cur(t.savings)} tone={t.savings > 0 ? 'warn' : 'good'} note={t.savings > 0 ? `${t.savings_pct ?? 0}% of what you spent with suppliers` : 'Nothing found this year'} />
        <Stat label="Spent with suppliers" value={cur(t.spend)} note={t.suppliers > 0 ? `${t.suppliers} supplier${t.suppliers === 1 ? '' : 's'}, plus direct expenses` : 'Direct expenses only; no supplier bills yet'} />
        <Stat label="Staff (payroll)" value={cur(t.payroll)} note="For scale; not part of the savings" />
        <Stat label="Recurring costs to review" value={cur(t.review_recurring)} note="Suppliers billing you most months" />
      </div>

      {found.map((f, i) => (
        <Card key={f.key} title={`${i + 1}. ${f.title}`} aside={<strong>{cur(f.money)}</strong>}>
          <p className="muted small">{f.how}</p>
          <div style={{ overflowX: 'auto' }}>
            <table className="table">
              <tbody>
                {f.list.slice(0, 10).map((row, n) => {
                  const [a, b, c] = cell(f.key, row, cur);
                  return <tr key={n}><td>{a}</td><td className="muted small">{b}</td><td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}>{c}</td></tr>;
                })}
              </tbody>
            </table>
          </div>
          {f.list.length > 10 && <p className="muted small">And {f.list.length - 10} more.</p>}
          <ul>{f.actions.map((a) => <li key={a}>{a}</li>)}</ul>
          <AddToPlan item={{ report: 'cost_cut', fkey: f.key, title: f.title, why: f.how, steps: f.actions, impact: f.money, link: '/dashboard/analytics/cost-cut' }} />
        </Card>
      ))}
      {clear.length > 0 && (
        <Card title="Checked and clear">
          <ul className="small">{clear.map((f) => <li key={f.key}>{f.title}: nothing found. <span className="muted">{f.how}</span></li>)}</ul>
        </Card>
      )}

      <Card title="Where the money goes" aside={<span className="muted small">By category</span>}>
        <table className="table">
          <thead><tr><th>Category</th><th style={{ textAlign: 'right' }}>Spend</th><th style={{ textAlign: 'right' }}>Share</th><th style={{ textAlign: 'right' }}>Suppliers</th></tr></thead>
          <tbody>
            {d.categories.map((c) => (
              <tr key={c.category}>
                <td>{c.category}<div style={{ height: 4, marginTop: 4, width: `${Math.max(c.share, 1)}%`, background: 'currentColor', opacity: 0.25, borderRadius: 2 }} /></td>
                <td style={{ textAlign: 'right' }}>{cur(c.spend)}</td><td style={{ textAlign: 'right' }}>{c.share}%</td><td style={{ textAlign: 'right' }}>{c.suppliers}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </Card>

      {d.suppliers.length > 0 && <Card title="Biggest suppliers">
        <table className="table">
          <tbody>
            {d.suppliers.map((s) => <tr key={s.supplier}><td>{s.supplier}</td><td className="muted small">{s.bills} bill{s.bills === 1 ? '' : 's'}</td><td style={{ textAlign: 'right' }}>{cur(s.spend)}</td><td style={{ textAlign: 'right' }}>{s.share}%</td></tr>)}
          </tbody>
        </table>
        {d.tail.suppliers > 0 && <p className="muted small">{d.tail.suppliers} small supplier{d.tail.suppliers === 1 ? '' : 's'} (under 1% each) took {d.tail.bills} bills for {cur(d.tail.spend)} in total. Each bill costs time to enter, approve and pay.</p>}
      </Card>}

      {(d.review.recurring.length > 0 || d.review.fragmented.length > 0) && (
        <Card title="Worth a second look" aside={<span className="muted small">No saving claimed</span>}>
          {d.review.recurring.length > 0 && (
            <>
              <p className="small"><strong>Recurring costs.</strong> Check each is still used, on the right plan, and priced like the market.</p>
              <table className="table">
                <tbody>{d.review.recurring.map((r) => <tr key={r.supplier}><td>{r.supplier}</td><td className="muted small">billed in {r.months} months, about {cur(r.monthly)} a month</td><td style={{ textAlign: 'right' }}>{cur(r.yearly)} a year</td></tr>)}</tbody>
              </table>
            </>
          )}
          {d.review.fragmented.length > 0 && (
            <>
              <p className="small"><strong>Categories split across many suppliers.</strong> Buying from fewer suppliers usually gets a better price and less admin.</p>
              <table className="table">
                <tbody>{d.review.fragmented.map((r) => <tr key={r.category}><td>{r.category}</td><td className="muted small">{r.suppliers} suppliers: {r.names.join(', ')}{r.suppliers > r.names.length ? '…' : ''}</td><td style={{ textAlign: 'right' }}>{cur(r.spend)}</td></tr>)}</tbody>
              </table>
            </>
          )}
        </Card>
      )}

      <p className="muted small">As of {d.as_of}, in {d.base}. Bills awaiting approval (drafts) are not counted. <Link href="/dashboard/analytics/diagnostic" className="no-print">Cash and profit diagnostic</Link> · <Link href="/dashboard/analytics/customer-profit" className="no-print">Profit by customer</Link></p>
    </>
  );
}
