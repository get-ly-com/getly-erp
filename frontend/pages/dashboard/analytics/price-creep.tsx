import { useCallback, useEffect, useState } from 'react';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { Card, Stat } from '@/components/PlanningKit';
import { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import p from '@/styles/planning.module.css';

// Supplier Price Creep Watch: what you pay each supplier for the same item over time, from your own
// supplier bills, with every rise, what it has cost so far, what it costs over a year and the best price
// seen from any supplier. Worked out by analytics.price_creep (migration 5400). Rules only, no AI.

type Item = {
  vendor_id: string; vendor: string; vendor_email: string | null; item: string; bills: number;
  first_unit: number; first_date: string; last_unit: number; last_date: string; last_bill: string;
  rise_pct: number; extra_so_far: number; next_year: number; best_unit: number; best_vendor: string | null;
};
type Result = {
  base: string; from: string; months: number; min_pct: number; items: Item[];
  total_so_far: number; total_next_year: number; suppliers: number;
};

const PERIODS = [6, 12, 24, 36];
const THRESHOLDS = [0, 3, 5, 10];

export default function PriceCreepPage() {
  return <AppShell><PriceCreep /></AppShell>;
}

function PriceCreep() {
  const [months, setMonths] = useState(12);
  const [minPct, setMinPct] = useState(3);
  const [data, setData] = useState<Result | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(false);

  const load = useCallback(async () => {
    setLoading(true); setError('');
    try {
      setData(await rpc<Result>('analytics', 'price_creep', { p_months: months, p_min_pct: minPct }));
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Could not check supplier prices');
    } finally {
      setLoading(false);
    }
  }, [months, minPct]);

  useEffect(() => { load(); }, [load]);

  return (
    <div className="stack">
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Supplier price creep</h1>
          <p className="muted">Small price rises from suppliers add up. Here is every one, what it costs you, and who is cheaper.</p>
        </div>
      </div>

      <Card title="Look at">
        <div className="form-grid">
          <label>Bills from the last
            <select value={months} onChange={(e) => setMonths(Number(e.target.value))}>
              {PERIODS.map((m) => <option key={m} value={m}>{m} months</option>)}
            </select>
          </label>
          <label>Show rises of at least
            <select value={minPct} onChange={(e) => setMinPct(Number(e.target.value))}>
              {THRESHOLDS.map((t) => <option key={t} value={t}>{t === 0 ? 'any rise' : `${t}%`}</option>)}
            </select>
          </label>
        </div>
      </Card>

      {error && <ErrorNotice message={error} onRetry={load} />}
      {!error && (loading || !data) && <SkeletonStats />}
      {!error && !loading && data && <Results data={data} />}
    </div>
  );
}

function Results({ data }: { data: Result }) {
  const { base, items } = data;
  return (
    <>
      <div className="stats">
        <Stat label="Paid extra so far" value={money(data.total_so_far, base)} tone={data.total_so_far > 0 ? 'bad' : undefined}
          note={`since ${data.from}`} />
        <Stat label="Extra over the next year" value={money(data.total_next_year, base)} tone={data.total_next_year > 0 ? 'bad' : undefined}
          note="if prices stay where they are" />
        <Stat label="Items gone up" value={String(items.length)} note={`from ${data.suppliers} supplier${data.suppliers === 1 ? '' : 's'}`} />
      </div>

      <Card title="Price rises" aside={<span className="muted small">Same item bought on at least two bills</span>}>
        {items.length === 0
          ? <p className="muted">No supplier has raised a price in this period. Nice.</p>
          : (
            <table className="table">
              <thead>
                <tr><th>Item</th><th>Supplier</th><th>Was</th><th>Now</th><th>Rise</th><th>Extra so far</th><th>Next year</th><th>Best seen</th><th /></tr>
              </thead>
              <tbody>
                {items.map((it) => <Row key={`${it.vendor_id}-${it.item}`} it={it} base={base} />)}
              </tbody>
            </table>
          )}
        <p className="muted small">
          Stock items are compared per unit. Other lines, such as a monthly service, are compared by the line amount.
        </p>
      </Card>
    </>
  );
}

function Row({ it, base }: { it: Item; base: string }) {
  const cheaperElsewhere = it.best_vendor && it.best_vendor !== it.vendor && Number(it.best_unit) < Number(it.last_unit);
  return (
    <tr>
      <td>{it.item}<div className="muted small">{it.bills} bills, last {it.last_bill}</div></td>
      <td>{it.vendor}</td>
      <td>{money(it.first_unit, base, 2)}<div className="muted small">{it.first_date}</div></td>
      <td>{money(it.last_unit, base, 2)}<div className="muted small">{it.last_date}</div></td>
      <td className={p.bad}>+{it.rise_pct}%</td>
      <td>{money(it.extra_so_far, base)}</td>
      <td className={p.bad}>{money(it.next_year, base)}</td>
      <td>
        {money(it.best_unit, base, 2)}
        {cheaperElsewhere && <div className={`small ${p.good}`}>{it.best_vendor}</div>}
      </td>
      <td><button type="button" className="small ghost" onClick={() => copyNote(it, base)}>Copy note</button></td>
    </tr>
  );
}

// A short, polite note asking the supplier to go back to the earlier price, ready to paste into an email
function supplierNote(it: Item, base: string) {
  const lines = [
    `Hello ${it.vendor},`,
    '',
    `We noticed the price for "${it.item}" has gone from ${money(it.first_unit, base, 2)} (${it.first_date}) to ${money(it.last_unit, base, 2)} on bill ${it.last_bill}, a rise of ${it.rise_pct}%.`,
    `We value working with you and would like to keep doing so. Could you bring the price back to ${money(it.first_unit, base, 2)}, or let us know what is behind the change?`
  ];
  if (it.best_vendor && it.best_vendor !== it.vendor && Number(it.best_unit) < Number(it.last_unit)) {
    lines.push(`For context, we have been quoted ${money(it.best_unit, base, 2)} for the same item elsewhere.`);
  }
  lines.push('', 'Thank you,');
  return lines.join('\n');
}

async function copyNote(it: Item, base: string) {
  try {
    await navigator.clipboard.writeText(supplierNote(it, base));
    toast.success(it.vendor_email ? `Note copied. Send it to ${it.vendor_email}` : 'Note copied');
  } catch {
    toast.error('Could not copy. Your browser blocked the clipboard.');
  }
}
