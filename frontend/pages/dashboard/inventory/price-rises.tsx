import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import BuyPriceBenchmark from '@/components/BuyPriceBenchmark';
import InventoryNav from '@/components/InventoryNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import PurchasePriceVariance from '@/components/PurchasePriceVariance';

// Price Creep Alarm (migration 5330): every stock item whose supplier price rose since the purchase before,
// what it cost over the last 90 days of buying, the margin hit, and a cheaper supplier you already used.
// Folded in from Supplier Price Creep Watch (5400, 5401): rises on services and other non-stock bill lines,
// what each rise costs over a year, and a ready note asking the supplier to go back to the old price.

const DAYS_PER_YEAR = 365;
const IMPACT_WINDOW_DAYS = 90;

type ServiceRise = {
  vendor_id: string; vendor: string; vendor_email: string | null; item: string; bills: number;
  first_unit: number; first_date: string; last_unit: number; last_date: string; last_bill: string;
  rise_pct: number; extra_so_far: number; next_year: number; best_unit: number; best_vendor: string | null;
};
type ServiceReport = { from: string; items: ServiceRise[]; total_so_far: number; total_next_year: number };

type NoteInput = { vendor: string; item: string; was: number; wasOn: string; now: number; rise: number; ref?: string;
  cheaper?: { price: number } | null; email?: string | null };

// A short, polite note asking the supplier to go back to the earlier price, ready to paste into an email
function supplierNote(n: NoteInput) {
  const lines = [
    `Hello ${n.vendor},`,
    '',
    `We noticed the price for "${n.item}" has gone from ${money(n.was)} (${formatDate(n.wasOn)}) to ${money(n.now)}${n.ref ? ` on ${n.ref}` : ''}, a rise of ${n.rise}%.`,
    `We value working with you and would like to keep doing so. Could you bring the price back to ${money(n.was)}, or let us know what is behind the change?`
  ];
  if (n.cheaper) lines.push(`For context, we have been charged ${money(n.cheaper.price)} for the same item elsewhere.`);
  lines.push('', 'Thank you,');
  return lines.join('\n');
}

async function copyNote(n: NoteInput) {
  try {
    await navigator.clipboard.writeText(supplierNote(n));
    toast.success(n.email ? `Note copied. Send it to ${n.email}` : 'Note copied');
  } catch {
    toast.error('Could not copy. Your browser blocked the clipboard.');
  }
}

function CopyNote(props: NoteInput) {
  return <button type="button" className="small ghost" onClick={() => copyNote(props)}>Copy note</button>;
}

export default function PriceRises() {
  return <AppShell><PriceRisesApp /></AppShell>;
}

type Rise = {
  item_id: string; item: string; sku: string | null; vendor_id: string; vendor: string | null;
  prev_price: number; prev_on: string; last_price: number; last_on: string; rise_pct: number;
  qty_90d: number; impact_90d: number; sell_price: number | null;
  margin_before_pct: number | null; margin_now_pct: number | null;
  cheaper_vendor: string | null; cheaper_price: number | null; cheaper_on: string | null;
};
type Report = { days: number; min_pct: number; rises: number; impact_90d: number; with_cheaper: number; items: Rise[] };

const PERIODS = [30, 90, 180, 365];
const THRESHOLDS = [3, 5, 10, 20];

function PriceRisesApp() {
  const [days, setDays] = useState(90);
  const [pct, setPct] = useState(5);
  const [r, setR] = useState<Report | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    setR(null);
    try { setR(await rpc<Report>('procure', 'price_creep', { p_days: days, p_min_pct: pct })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [days, pct]);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head"><div>
      <h1>Supplier price rises</h1>
      <p className="muted">Each time a supplier charges more for an item than the time before, it shows here with what it has cost you and who sold it cheaper. Read from your purchase orders and bills, in your home currency.</p>
    </div></div>
  );
  const filters = (
    <div className="row" style={{ gap: 12, flexWrap: 'wrap' }}>
      <label>Bought in the last{' '}
        <select value={days} onChange={(e) => setDays(Number(e.target.value))}>{PERIODS.map((p) => <option key={p} value={p}>{p} days</option>)}</select>
      </label>
      <label>Rise of at least{' '}
        <select value={pct} onChange={(e) => setPct(Number(e.target.value))}>{THRESHOLDS.map((p) => <option key={p} value={p}>{p}%</option>)}</select>
      </label>
    </div>
  );
  if (error) return <div className="stack"><InventoryNav />{head}<ErrorNotice title="Price rises didn’t load" message={error} onRetry={load} /></div>;
  if (!r) return <div className="stack"><InventoryNav />{head}{filters}<SkeletonTable rows={5} columns={6} /></div>;

  return (
    <div className="stack">
      <InventoryNav />
      {head}
      {filters}
      {r.items.length === 0 ? (
        <EmptyState title="No price rises" line={`No supplier charged ${r.min_pct}% or more than the time before, on items bought in the last ${r.days} days.`} />
      ) : (
        <>
          <section className="card">
            <strong style={{ fontSize: 18 }}>{r.rises} price rise{r.rises === 1 ? '' : 's'} cost you {money(r.impact_90d)} over the last 90 days of buying.</strong>
            <p className="muted" style={{ margin: '6px 0 0' }}>At the same buying pace that is about {money(r.impact_90d * DAYS_PER_YEAR / IMPACT_WINDOW_DAYS)} a year.</p>
            {r.with_cheaper > 0 && <p className="muted" style={{ margin: '6px 0 0' }}>For {r.with_cheaper} of them, another supplier you used this year was cheaper.</p>}
          </section>
          <div className="table-wrap"><table>
            <thead><tr><th>Item</th><th>Supplier</th><th>Was</th><th>Now</th><th>Rise</th><th>Cost to you (90 days)</th><th>Your margin</th><th>Cheaper option</th><th /></tr></thead>
            <tbody>{r.items.map((x) => (
              <tr key={`${x.item_id}-${x.vendor_id}`}>
                <td><Link href={`/dashboard/inventory?item=${x.item_id}`}>{x.item}</Link>{x.sku && <div className="muted small">{x.sku}</div>}</td>
                <td>{x.vendor || '—'}</td>
                <td>{money(x.prev_price)}<div className="muted small">{formatDate(x.prev_on)}</div></td>
                <td>{money(x.last_price)}<div className="muted small">{formatDate(x.last_on)}</div></td>
                <td><span className="badge failed">+{x.rise_pct}%</span></td>
                <td>{money(x.impact_90d)}<div className="muted small">{x.qty_90d} bought</div></td>
                <td>{x.margin_now_pct == null ? '—' : `${x.margin_before_pct}% → ${x.margin_now_pct}%`}</td>
                <td>{x.cheaper_vendor ? <>{x.cheaper_vendor} at {money(Number(x.cheaper_price))}<div className="muted small">{formatDate(String(x.cheaper_on))}</div></> : <span className="muted">None found</span>}</td>
                <td><CopyNote vendor={x.vendor || 'there'} item={x.item} was={x.prev_price} wasOn={x.prev_on} now={x.last_price}
                  rise={x.rise_pct} cheaper={x.cheaper_price != null ? { price: Number(x.cheaper_price) } : null} /></td>
              </tr>))}</tbody>
          </table></div>
        </>
      )}
      <BuyPriceBenchmark />
      <ServiceRises minPct={pct} />
      <PurchasePriceVariance />
    </div>
  );
}

// Rises on bill lines that are not stock items (services, contracts, supplies booked straight to expense).
// A line amount is the price here, because bills keep a quantity only on stock lines.
function ServiceRises({ minPct }: { minPct: number }) {
  const [s, setS] = useState<ServiceReport | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    setS(null);
    try { setS(await rpc<ServiceReport>('analytics', 'price_creep', { p_months: 12, p_min_pct: minPct, p_services_only: true })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [minPct]);
  useEffect(() => { load(); }, [load]);

  if (error) return <ErrorNotice title="Service price rises didn’t load" message={error} onRetry={load} />;
  if (!s) return <SkeletonTable rows={3} columns={6} />;
  return (
    <section className="card">
      <h3 style={{ marginTop: 0 }}>Services and other bills</h3>
      {s.items.length === 0 ? (
        <p className="muted">No service or other non-stock bill went up {minPct}% or more in the last 12 months.</p>
      ) : (
        <>
          <p className="muted">These rises cost {money(s.total_so_far)} since {formatDate(s.from)}, and about {money(s.total_next_year)} over the next year if prices stay where they are.</p>
          <div className="table-wrap"><table>
            <thead><tr><th>What</th><th>Supplier</th><th>Was</th><th>Now</th><th>Rise</th><th>Extra so far</th><th>Next year</th><th>Cheaper option</th><th /></tr></thead>
            <tbody>{s.items.map((x) => {
              const cheaper = x.best_vendor && x.best_vendor !== x.vendor && Number(x.best_unit) < Number(x.last_unit);
              return (
                <tr key={`${x.vendor_id}-${x.item}`}>
                  <td>{x.item}<div className="muted small">{x.bills} bills, last {x.last_bill}</div></td>
                  <td>{x.vendor}</td>
                  <td>{money(x.first_unit)}<div className="muted small">{formatDate(x.first_date)}</div></td>
                  <td>{money(x.last_unit)}<div className="muted small">{formatDate(x.last_date)}</div></td>
                  <td><span className="badge failed">+{x.rise_pct}%</span></td>
                  <td>{money(x.extra_so_far)}</td>
                  <td>{money(x.next_year)}</td>
                  <td>{cheaper ? <>{x.best_vendor} at {money(x.best_unit)}</> : <span className="muted">None found</span>}</td>
                  <td><CopyNote vendor={x.vendor} item={x.item} was={x.first_unit} wasOn={x.first_date} now={x.last_unit}
                    rise={x.rise_pct} ref={`bill ${x.last_bill}`} email={x.vendor_email} cheaper={cheaper ? { price: Number(x.best_unit) } : null} /></td>
                </tr>
              );
            })}</tbody>
          </table></div>
        </>
      )}
    </section>
  );
}
