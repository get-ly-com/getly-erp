// Register sales report (commerce.pos_sales_report, migration 1614). Plain sums over the register's own
// sales: by hour, by weekday, by who rang them up, by payment method, and the best sellers. Rules only, no AI.
// Hides itself if the report can't be loaded (for example before the migration is applied).
import { useCallback, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import { amount, money0 } from '@/components/ShopNav';
import { SkeletonStats } from '@/components/Skeleton';
import Stat from '@/components/ui/Stat';
import Segmented from '@/components/ui/Segmented';
import { BarChart } from '@/components/ui/DataViz';
import { rpc } from '@/lib/db';
import s from '@/styles/shop.module.css';

type Period = '7' | '30' | '90';
const PERIODS: { value: Period; label: string }[] = [{ value: '7', label: '7 days' }, { value: '30', label: '30 days' }, { value: '90', label: '90 days' }];
const WEEKDAYS = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const METHODS: Record<string, string> = { cash: 'Cash', card: 'Card', gift_card: 'Gift card', bank: 'Bank transfer', online: 'Online' };

const n = (v: any) => Number(v || 0);
const plural = (count: number, one: string, many: string) => (count === 1 ? `1 ${one}` : `${count} ${many}`);
const hourLabel = (h: number) => new Date(2000, 0, 1, h).toLocaleTimeString(undefined, { hour: 'numeric' });

function versus(now: number, before: number) {
  if (!before) return now ? 'nothing in the period before' : 'same as the period before';
  const pct = Math.round(((now - before) / Math.abs(before)) * 100);
  if (pct === 0) return 'same as the period before';
  return `${pct > 0 ? 'up' : 'down'} ${Math.abs(pct)}% on the period before`;
}

function browserZone() {
  try { return Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC'; } catch { return 'UTC'; }
}

export default function PosSalesReport() {
  const [days, setDays] = useState<Period>('30');
  const [data, setData] = useState<any>(null);
  const [failed, setFailed] = useState(false);
  const [loading, setLoading] = useState(true);

  const load = useCallback(async () => {
    setLoading(true);
    try {
      setData(await rpc('commerce', 'pos_sales_report', { p_days: Number(days), p_tz: browserZone() }));
    } catch {
      setFailed(true);
    } finally {
      setLoading(false);
    }
  }, [days]);
  useEffect(() => { load(); }, [load]);

  if (failed) return null;

  const head = (
    <div className={s.title}>
      <h2 id="register-sales-h" style={{ margin: 0, fontSize: 'inherit' }}>Register sales <span className="muted small">Sales rung up at the register, with tax</span></h2>
      <Segmented label="Sales period" size="sm" value={days} onChange={setDays} options={PERIODS} />
    </div>
  );
  if (!data) return <section className="card" aria-labelledby="register-sales-h">{head}<SkeletonStats count={4} /></section>;

  const cur = data.currency;
  const fmt = money0(cur);
  const t = data.totals || {};
  const p = data.previous || {};
  const sales = n(t.sales);
  const hours: any[] = data.by_hour || [];
  const weekdays: any[] = data.by_weekday || [];
  const staff: any[] = data.by_staff || [];
  const methods: any[] = data.by_method || [];
  const top: any[] = data.top_items || [];
  const busiest = hours.reduce<any>((b, r) => (n(r.total) > n(b?.total) ? r : b), null);
  const bestDay = weekdays.reduce<any>((b, r) => (n(r.total) > n(b?.total) ? r : b), null);
  // Only show the hours the shop actually trades, so the chart isn't mostly empty
  const traded = hours.filter((r) => n(r.sales) > 0).map((r) => n(r.hour));
  const first = traded.length ? Math.min(...traded) : 9;
  const last = traded.length ? Math.max(...traded) : 17;
  const hourRows = hours.filter((r) => n(r.hour) >= first && n(r.hour) <= last).map((r) => ({
    key: String(r.hour), label: hourLabel(n(r.hour)), value: n(r.total), detail: plural(n(r.sales), 'sale', 'sales')
  }));
  const dayRows = weekdays.map((r) => ({ key: String(r.day), label: WEEKDAYS[n(r.day) - 1], value: n(r.total), detail: plural(n(r.sales), 'sale', 'sales') }));

  return (
    <section className="card stack" aria-labelledby="register-sales-h" aria-busy={loading || undefined}>
      {head}
      <div className="stats">
        <Stat label="Sales" value={amount(t.gross, cur)} note={`${plural(sales, 'sale', 'sales')}, ${versus(n(t.gross), n(p.gross))}`} />
        <Stat label="After refunds" value={amount(t.net, cur)} tone={n(t.refunds) > 0 ? 'warn' : undefined}
          note={n(t.refunds) > 0 ? `${amount(t.refunds, cur)} refunded` : 'No refunds'} />
        <Stat label="Average sale" value={amount(t.average, cur)} note={`${plural(n(t.items), 'item', 'items')} sold`} />
        <Stat label="Tax and discounts" value={amount(t.tax, cur)} note={`Tax collected, ${amount(t.discounts, cur)} given in discounts`} />
      </div>

      {sales === 0 ? (
        <EmptyState compact icon="clock" title={`No register sales in the last ${data.days} days`} line="Sales from the register show up here, by hour, day, staff member and payment method." />
      ) : (
        <>
          <div className={s.grid}>
            <BarChart label={`Sales by hour, last ${data.days} days`} fmt={fmt} rows={hourRows}
              summary={busiest ? <>Busiest hour <b>{hourLabel(n(busiest.hour))}</b>, {fmt(n(busiest.total))}</> : null} />
            <BarChart label={`Sales by day of the week, last ${data.days} days`} fmt={fmt} rows={dayRows}
              summary={bestDay ? <>Best day <b>{WEEKDAYS[n(bestDay.day) - 1]}</b>, {fmt(n(bestDay.total))}</> : null} />
          </div>
          <p className="muted small" style={{ margin: 0 }}>Times are in {data.tz}.</p>

          <div className={s.grid}>
            <div>
              <h3 className={s.title}>By staff member</h3>
              <ul className={s.rows} aria-label="Sales by staff member">
                {staff.map((row, i) => (
                  <li key={`${row.name}-${i}`}>
                    <span>{row.name} <span className="muted small">{plural(n(row.sales), 'sale', 'sales')} · {amount(row.average, cur)} average</span></span>
                    <span className={s.num}>{amount(row.total, cur)}</span>
                  </li>
                ))}
              </ul>
            </div>
            <div>
              <h3 className={s.title}>By payment method</h3>
              {methods.length === 0
                ? <p className="muted small">No payments recorded against these sales.</p>
                : (
                  <ul className={s.rows} aria-label="Payments by method">
                    {methods.map((row) => (
                      <li key={row.method}>
                        <span>{METHODS[row.method] || row.method} <span className="muted small">{plural(n(row.payments), 'payment', 'payments')}{n(row.refunded) > 0 ? ` · ${amount(row.refunded, cur)} refunded` : ''}</span></span>
                        <span className={s.num}>{amount(row.taken, cur)}</span>
                      </li>
                    ))}
                  </ul>
                )}
            </div>
          </div>

          <div>
            <h3 className={s.title}>Best sellers at the register</h3>
            <ul className={s.rows} aria-label="Best sellers at the register">
              {top.map((row, i) => (
                <li key={`${row.name}-${i}`}>
                  <span>{row.name} <span className="muted small">{n(row.quantity)} sold</span></span>
                  <span className={s.num}>{amount(row.revenue, cur)} <span className="muted small">before tax</span></span>
                </li>
              ))}
            </ul>
          </div>
        </>
      )}
    </section>
  );
}
