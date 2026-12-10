import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AddToPlan from '@/components/AddToPlan';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import { SortTh, useSort } from '@/components/AccountingKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Card, Stat } from '@/components/PlanningKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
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
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  // manual = the Refresh button or Try again; the status line then says when the figures were worked out
  const load = useCallback(async (manual = false) => {
    setBusy(true);
    try {
      setData(await rpc<Plan>('analytics', 'cost_cut_plan')); setError('');
      if (manual) setNotice(`Updated at ${new Date().toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}`);
    } catch (err: any) { setError(err.message); setNotice(''); } finally { setBusy(false); }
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
        <div className="row no-print">
          <span className="muted small" role="status" aria-live="polite">{busy && data ? 'Refreshing…' : notice}</span>
          {data && <button type="button" disabled={busy} onClick={() => load(true)}>Refresh</button>}
          {data?.enough_data && <button type="button" onClick={() => window.print()}>Print or save as PDF</button>}
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={() => load(true)} />}
      {!data && !error && <div role="status" aria-label="Loading the cost cut plan"><SkeletonStats /><SkeletonTable rows={5} /></div>}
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
        <Stat label="Spent with suppliers" value={cur(t.spend)} note={t.suppliers > 0 ? `${plural(t.suppliers, 'supplier')}, plus direct expenses` : 'Direct expenses only; no supplier bills yet'} />
        <Stat label="Staff (payroll)" value={cur(t.payroll)} note="For scale; not part of the savings" />
        <Stat label="Recurring costs to review" value={cur(t.review_recurring)} note="Suppliers billing you most months" />
      </div>

      {found.map((f, i) => (
        <Card key={f.key} title={`${i + 1}. ${f.title}`} aside={<strong>{cur(f.money)}</strong>}>
          <p className="muted small">{f.how}</p>
          <div className="table-wrap">
            <table className="table">
              <tbody>
                {f.list.slice(0, 10).map((row, n) => {
                  const [a, b, c] = cell(f.key, row, cur);
                  return <tr key={n}><td>{a}</td><td className="muted small">{b}</td><td className="num" style={{ whiteSpace: 'nowrap' }}>{c}</td></tr>;
                })}
              </tbody>
            </table>
          </div>
          {f.list.length > 10 && <p className="muted small">And {(f.list.length - 10).toLocaleString()} more.</p>}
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
        <CategoryTable rows={d.categories} cur={cur} />
      </Card>

      {d.suppliers.length > 0 && <Card title="Biggest suppliers">
        <SupplierTable rows={d.suppliers} cur={cur} />
        {d.tail.suppliers > 0 && <p className="muted small">{plural(d.tail.suppliers, 'small supplier')} (under 1% each) took {plural(d.tail.bills, 'bill')} for {cur(d.tail.spend)} in total. Each bill costs time to enter, approve and pay.</p>}
      </Card>}

      {(d.review.recurring.length > 0 || d.review.fragmented.length > 0) && (
        <Card title="Worth a second look" aside={<span className="muted small">No saving claimed</span>}>
          {d.review.recurring.length > 0 && (
            <>
              <p className="small"><strong>Recurring costs.</strong> Check each is still used, on the right plan, and priced like the market.</p>
              <div className="table-wrap"><table className="table">
                <tbody>{d.review.recurring.map((r) => <tr key={r.supplier}><td>{r.supplier}</td><td className="muted small">billed in {r.months} months, about {cur(r.monthly)} a month</td><td className="num">{cur(r.yearly)} a year</td></tr>)}</tbody>
              </table></div>
            </>
          )}
          {d.review.fragmented.length > 0 && (
            <>
              <p className="small"><strong>Categories split across many suppliers.</strong> Buying from fewer suppliers usually gets a better price and less admin.</p>
              <div className="table-wrap"><table className="table">
                <tbody>{d.review.fragmented.map((r) => <tr key={r.category}><td>{r.category}</td><td className="muted small">{r.suppliers} suppliers: {r.names.join(', ')}{r.suppliers > r.names.length ? '…' : ''}</td><td className="num">{cur(r.spend)}</td></tr>)}</tbody>
              </table></div>
            </>
          )}
        </Card>
      )}

      <p className="muted small">As of {d.as_of}, in {d.base}. Bills awaiting approval (drafts) are not counted. <Link href="/dashboard/analytics/diagnostic" className="no-print">Cash and profit diagnostic</Link> · <Link href="/dashboard/analytics/customer-profit" className="no-print">Profit by customer</Link></p>
    </>
  );
}

type Category = Plan['categories'][number];
type Supplier = Plan['suppliers'][number];
const plural = (n: number, one: string) => `${n.toLocaleString()} ${one}${n === 1 ? '' : 's'}`;

// Spend by category, sortable; the thin bar under each name shows its share of the total
function CategoryTable({ rows, cur }: { rows: Category[]; cur: (v: number) => string }) {
  const { sorted, sort, toggle } = useSort<Category>(rows, (r, k) => r[k as keyof Category]);
  if (rows.length === 0) return <EmptyState compact icon="category" title="No spend by category yet" line="Categories fill in from supplier bill lines and expenses." />;
  return (
    <div className="table-wrap">
      <table className="table">
        <thead>
          <tr>
            <SortTh sortKey="category" sort={sort} onSort={toggle}>Category</SortTh>
            <SortTh sortKey="spend" sort={sort} onSort={toggle} numeric>Spend</SortTh>
            <SortTh sortKey="share" sort={sort} onSort={toggle} numeric>Share</SortTh>
            <SortTh sortKey="suppliers" sort={sort} onSort={toggle} numeric>Suppliers</SortTh>
          </tr>
        </thead>
        <tbody>
          {sorted.map((c) => (
            <tr key={c.category}>
              <td>{c.category}<div aria-hidden="true" style={{ height: 4, marginTop: 4, width: `${Math.max(c.share, 1)}%`, background: 'var(--accent)', opacity: 0.35, borderRadius: 2 }} /></td>
              <td className="num">{cur(c.spend)}</td><td className="num">{c.share}%</td><td className="num">{c.suppliers.toLocaleString()}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

// Biggest suppliers, sortable by name, bills, spend or share
function SupplierTable({ rows, cur }: { rows: Supplier[]; cur: (v: number) => string }) {
  const { sorted, sort, toggle } = useSort<Supplier>(rows, (r, k) => r[k as keyof Supplier]);
  return (
    <div className="table-wrap">
      <table className="table">
        <thead>
          <tr>
            <SortTh sortKey="supplier" sort={sort} onSort={toggle}>Supplier</SortTh>
            <SortTh sortKey="bills" sort={sort} onSort={toggle} numeric>Bills</SortTh>
            <SortTh sortKey="spend" sort={sort} onSort={toggle} numeric>Spend</SortTh>
            <SortTh sortKey="share" sort={sort} onSort={toggle} numeric>Share</SortTh>
          </tr>
        </thead>
        <tbody>
          {sorted.map((s) => <tr key={s.supplier}><td>{s.supplier}</td><td className="num muted small">{plural(s.bills, 'bill')}</td><td className="num">{cur(s.spend)}</td><td className="num">{s.share}%</td></tr>)}
        </tbody>
      </table>
    </div>
  );
}
