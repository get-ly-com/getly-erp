import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount, useWords } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { pluralize } from '@/lib/industry';
import FreeGoodsCost from '@/components/FreeGoodsCost';
import ShopListingCheck from '@/components/ShopListingCheck';
import BundleFinder from '@/components/BundleFinder';
import SalesHourHeatmap from '@/components/SalesHourHeatmap';
import ShopNav, { StatusBadge, UnpaidBadge, amount, money0 } from '@/components/ShopNav';
import Stat from '@/components/ui/Stat';
import Segmented from '@/components/ui/Segmented';
import { BarChart, ShareBar } from '@/components/ui/DataViz';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import s from '@/styles/shop.module.css';

export default function ShopOverview() {
  return <AppShell><OverviewApp /></AppShell>;
}

function OverviewApp() {
  const account = useAccount();
  const words = useWords();
  const [data, setData] = useState<any>(null);
  const [setup, setSetup] = useState<any>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try {
      const [overview, checklist] = await Promise.all([rpc('commerce', 'overview'), rpc('commerce', 'setup_checklist').catch(() => null)]);
      setData(overview);
      setSetup(checklist);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head">
      <div>
        <h1>Shop</h1>
        <p className="muted">Your online shop and the register in one place. Every sale lands in Accounting and Inventory by itself.</p>
      </div>
      {account?.canEdit && <Link href="/dashboard/shop/register" className="button primary"><Icon name="money" size={16} /> Open register</Link>}
    </div>
  );

  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="The shop didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={5} columns={4} /></div>;

  const cur = data.currency;
  const today = data.today || {};
  const week: any[] = data.week || [];
  const fmt = money0(cur);
  const storeTotal = week.reduce((sum, d) => sum + Number(d.store), 0);
  const onlineTotal = week.reduce((sum, d) => sum + Number(d.online), 0);
  const best = week.reduce<any>((b, d) => (!b || Number(d.store) + Number(d.online) > Number(b.store) + Number(b.online) ? d : b), null);
  const outCount = data.low_stock.filter((i: any) => Number(i.quantity) <= 0).length;
  const attention = [
    data.to_ship > 0 && { label: `${data.to_ship} ${data.to_ship === 1 ? 'order' : 'orders'} to ship`, href: '/dashboard/shop/orders?status=to_ship', cta: 'Ship', tone: 'warn' },
    data.unpaid > 0 && { label: `${data.unpaid} unpaid ${data.unpaid === 1 ? 'order' : 'orders'}`, href: '/dashboard/shop/orders?status=unpaid', cta: 'Chase', tone: 'danger' },
    outCount > 0 && { label: `${outCount} ${outCount === 1 ? 'product' : 'products'} out of stock`, href: '/dashboard/inventory/reorder', cta: 'Reorder', tone: 'danger' },
    data.low_stock.length - outCount > 0 && { label: `${data.low_stock.length - outCount} running low`, href: '/dashboard/inventory/reorder', cta: 'Reorder', tone: 'warn' },
    !data.shift && account?.canEdit && { label: 'Register is closed', href: '/dashboard/shop/shifts', cta: 'Open', tone: 'warn' }
  ].filter(Boolean) as { label: string; href: string; cta: string; tone: string }[];
  const shopUrl = data.shop.slug ? `https://app.erpjoy.com/shop/${data.shop.slug}` : '';

  return (
    <div className="stack">
      <ShopNav />
      {head}

      {!data.shop.saved || !data.shop.enabled ? (
        <div className={`card ${s.banner}`}>
          <div>
            <strong>{data.shop.saved ? 'Your online shop is switched off' : 'Set up your online shop'}</strong>
            <p className="muted" style={{ margin: '2px 0 0' }}>Choose a web address and the products you sell online. The register works straight away.</p>
          </div>
          <Link href="/dashboard/shop/settings" className="button">Shop settings</Link>
        </div>
      ) : (
        <div className={`card ${s.banner}`}>
          <div className={s.linkBox}>
            <strong>Your shop is open</strong>
            <code>{shopUrl}</code>
          </div>
          <a className="button" href={shopUrl} target="_blank" rel="noreferrer">View shop <Icon name="external" size={14} /></a>
        </div>
      )}

      {setup && setup.done < setup.total && <SetupChecklist setup={setup} />}

      <ShopListingCheck currency={cur} />
      {account?.isManager && <BundleFinder />}

      <SalesHourHeatmap />

      <section className="card" aria-labelledby="attention-h">
        <h2 id="attention-h" className={s.title}>Needs attention</h2>
        {attention.length === 0
          ? <EmptyState compact tone="done" icon="check" title="All caught up" line="Nothing to ship, nothing unpaid and no shelf is running low." />
          : (
            <ul className={s.attention}>
              {attention.map((a) => (
                <li key={a.label}><Link href={a.href}><span className={a.tone === 'danger' ? s.dangerDot : s.warnDot}>{a.label}</span><span className="muted small">{a.cta} &rarr;</span></Link></li>
              ))}
            </ul>
          )}
      </section>

      <div className="stats">
        <Stat label="Online today" value={amount(today.online_sales, cur)} note={today.online_orders === 1 ? '1 order' : `${today.online_orders || 0} orders`} />
        <Stat label="In store today" value={amount(today.store_sales, cur)} note={`${today.store_sales_count === 1 ? '1 sale' : `${today.store_sales_count || 0} sales`}${Number(data.refunds_today) > 0 ? `, ${amount(data.refunds_today, cur)} refunded` : ''}`} />
        <Stat href="/dashboard/shop/orders?status=to_ship" label={`${pluralize(words.order)} to ship`} value={data.to_ship} tone={data.to_ship > 0 ? 'warn' : 'good'} note={data.unpaid ? `${data.unpaid} not paid yet` : 'Everything is paid'} />
        <Stat href="/dashboard/shop/shifts" label="Register" value={data.shift ? 'Open' : 'Closed'} note={data.shift ? `${amount(data.shift.expected_cash, cur)} expected in the drawer` : 'Open it with a float to take sales'} />
      </div>

      <ProfitSection />
      <FreeGoodsCost />

      <div className={s.grid}>
        <section className="card" aria-labelledby="week-h">
          <h2 id="week-h" className={s.title}>Last 14 days <span className="muted small">{amount(storeTotal + onlineTotal, cur)} total</span></h2>
          <BarChart label="Sales per day, last 14 days" fmt={fmt}
            rows={week.map((d) => ({ key: d.day, label: new Date(`${d.day}T12:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short' }), value: Number(d.store) + Number(d.online) }))}
            summary={<>Best day <b>{best ? fmt(Number(best.store) + Number(best.online)) : fmt(0)}</b>{best ? ` on ${formatDate(best.day)}` : ''}</>} />
          <ShareBar title="Where sales came from" total={storeTotal + onlineTotal} fmt={fmt}
            parts={[{ label: 'In store', amount: storeTotal, tone: 'accent' }, { label: 'Online', amount: onlineTotal, tone: 'good' }]} />
          <details className="small">
            <summary>Show as table</summary>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Day</th><th className="num">In store</th><th className="num">Online</th></tr></thead>
                <tbody>{week.map((d) => <tr key={d.day}><td>{formatDate(d.day)}</td><td className="num">{amount(d.store, cur)}</td><td className="num">{amount(d.online, cur)}</td></tr>)}</tbody>
              </table>
            </div>
          </details>
        </section>

        <section className="card">
          <h2 className={s.title}>Top products <span className="muted small">Last 30 days, after returns</span></h2>
          {data.top_products.length === 0
            ? <EmptyState compact icon="item" title="No sales yet" line="Your best sellers show here after the first few orders." />
            : (
              <ul className={s.rows}>
                {data.top_products.map((p: any) => (
                  <li key={`${p.item_id}-${p.name}`}><span>{p.name} <span className="muted small">{p.quantity} sold</span></span><span className={s.num}>{amount(p.revenue, cur)}</span></li>
                ))}
              </ul>
            )}
        </section>

        <section className="card">
          <h2 className={s.title}>Low stock <Link href="/dashboard/inventory/reorder" className="small">Reorder</Link></h2>
          {data.low_stock.length === 0
            ? <EmptyState compact tone="done" icon="inventory" title="Shelves look good" line="Nothing you sell is at or under its reorder level." />
            : (
              <ul className={s.rows}>
                {data.low_stock.map((i: any) => (
                  <li key={i.id}>
                    <span>{i.name}{i.online && <span className="muted small"> · online</span>}</span>
                    <span className={`badge ${Number(i.quantity) <= 0 ? 'out' : 'low'}`}>{Number(i.quantity) <= 0 ? 'Out of stock' : `${i.quantity} left`}</span>
                  </li>
                ))}
              </ul>
            )}
        </section>
      </div>

      <section className="card">
        <h2 className={s.title}>Latest orders and sales <Link href="/dashboard/shop/orders" className="small">See all</Link></h2>
        {data.recent.length === 0
          ? <EmptyState compact icon="invoice" title="No orders yet" line="Take a sale at the register, or share your shop link to get the first online order." action={{ label: 'Open register', href: '/dashboard/shop/register' }} />
          : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>{words.order}</th><th>{words.customer}</th><th className={s.hidePhone}>Where</th><th>Status</th><th className="num">Total</th></tr></thead>
                <tbody>
                  {data.recent.map((o: any) => (
                    <tr key={o.id}>
                      <td><Link href={`/dashboard/shop/orders?id=${o.id}`}>#{o.number}</Link><div className="muted small">{new Date(o.created_at).toLocaleString()}</div></td>
                      <td>{o.customer_name}</td>
                      <td className={s.hidePhone}>{o.channel === 'pos' ? 'In store' : 'Online'}</td>
                      <td><StatusBadge status={o.status} /> <UnpaidBadge order={o} /></td>
                      <td className="num">{amount(o.total, cur)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
      </section>
    </div>
  );
}

// Online shop setup: each step is a fact in the books (commerce.setup_checklist, migration 1503)
function SetupChecklist({ setup }: { setup: any }) {
  const pct = Math.round((setup.done / setup.total) * 100);
  const next = setup.steps.find((st: any) => !st.done);
  return (
    <section className="card" aria-labelledby="setup-h">
      <div className={s.setupHead}>
        <h2 id="setup-h">Finish setting up your online shop</h2>
        <span className="muted small"><b className={s.num}>{setup.done}</b> of {setup.total} done</span>
      </div>
      <div className={s.readyBar} role="progressbar" aria-label="Setup progress" aria-valuemin={0} aria-valuemax={setup.total} aria-valuenow={setup.done}><i style={{ width: `${pct}%` }} /></div>
      <ol className={s.steps}>
        {setup.steps.map((st: any) => (
          <li key={st.key} className={st.done ? s.stepDone : ''}>
            <Link href={st.href} className="step-link" aria-current={next?.key === st.key ? 'step' : undefined} style={next?.key === st.key ? { borderColor: 'var(--text)' } : undefined}>
              <span className={s.stepDot} aria-hidden="true">{st.done && <Icon name="check" size={12} strokeWidth={3} />}</span>
              <span><strong>{st.label}</strong><small>{st.done ? 'Done' : st.line}</small></span>
              <span className="sr-only">{st.done ? '(done)' : '(to do)'}</span>
            </Link>
          </li>
        ))}
      </ol>
    </section>
  );
}

// True profit, not just sales (commerce.profit_summary, migration 1519). Cost of goods comes from the stock
// movements posted with each order's invoice, or today's average cost when the stock has not moved yet.
type Period = '7' | '30' | '90';
const PERIODS: { value: Period; label: string }[] = [{ value: '7', label: '7 days' }, { value: '30', label: '30 days' }, { value: '90', label: '90 days' }];

function change(now: number, before: number) {
  if (!before) return now ? 'nothing in the period before' : 'same as the period before';
  const pct = Math.round(((now - before) / Math.abs(before)) * 100);
  if (pct === 0) return 'same as the period before';
  return `${pct > 0 ? 'up' : 'down'} ${Math.abs(pct)}% on the period before`;
}

function ProfitSection() {
  const [days, setDays] = useState<Period>('30');
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);

  const load = useCallback(async () => {
    setLoading(true);
    try {
      setData(await rpc('commerce', 'profit_summary', { p_days: Number(days) }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  }, [days]);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className={s.title}>
      <h2 id="profit-h" style={{ margin: 0, fontSize: 'inherit' }}>Profit <span className="muted small">Before card fees and your own delivery costs</span></h2>
      <Segmented label="Profit period" size="sm" value={days} onChange={setDays} options={PERIODS} />
    </div>
  );

  if (error) return <section className="card" aria-labelledby="profit-h">{head}<ErrorNotice title="Profit didn’t load" message={error} onRetry={load} /></section>;
  if (!data) return <section className="card" aria-labelledby="profit-h">{head}<SkeletonStats count={4} /></section>;

  const cur = data.currency;
  const fmt = money0(cur);
  const n = (v: any) => Number(v || 0);
  const t = data.totals || {};
  const p = data.previous || {};
  const pct = (v: any) => (v == null ? '–' : `${n(v).toLocaleString(undefined, { maximumFractionDigits: 1 })}%`);
  const cap = (text: string) => text.charAt(0).toUpperCase() + text.slice(1);
  const marginNow = t.margin_pct == null ? null : n(t.margin_pct);
  const marginBefore = p.margin_pct == null ? null : n(p.margin_pct);
  const marginNote = marginNow == null ? 'No sales in this period'
    : marginBefore == null ? 'Nothing to compare with yet'
      : marginNow === marginBefore ? 'Same as the period before'
        : `${marginNow > marginBefore ? 'Up' : 'Down'} ${Math.abs(Math.round((marginNow - marginBefore) * 10) / 10)} points on the period before`;

  // 90 days is too many bars to read, so it shows weeks
  const byDay: any[] = data.by_day || [];
  const weekly = byDay.length > 31;
  const short = (day: string) => new Date(`${day}T12:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
  const bars: { key: string; label: string; value: number; detail?: string }[] = weekly
    ? byDay.reduce<{ key: string; label: string; value: number; revenue: number }[]>((out, d, i) => {
      if (i % 7 === 0) out.push({ key: d.day, label: `the week of ${short(d.day)}`, value: 0, revenue: 0 });
      out[out.length - 1].value += n(d.profit);
      out[out.length - 1].revenue += n(d.revenue);
      return out;
    }, []).map((b) => ({ key: b.key, label: b.label, value: Math.round(b.value * 100) / 100, detail: `${fmt(b.revenue)} revenue` }))
    : byDay.map((d) => ({
      key: d.day,
      label: short(d.day),
      value: n(d.profit),
      detail: `${fmt(n(d.revenue))} revenue, ${d.orders === 1 ? '1 order' : `${d.orders} orders`}`
    }));
  const bestBar = bars.reduce<{ label: string; value: number } | null>((b, r) => (!b || r.value > b.value ? r : b), null);
  const channels: any[] = data.by_channel || [];
  const top: any[] = data.top_products || [];
  const thin: any[] = data.thin_margin || [];
  const below = data.thin_margin_below_pct ?? 20;

  return (
    <section className="card stack" aria-labelledby="profit-h" aria-busy={loading || undefined}>
      {head}
      <div className="stats">
        <Stat label="Revenue" value={amount(t.revenue, cur)} note={`Before tax, ${change(n(t.revenue), n(p.revenue))}`} />
        <Stat label="Profit" value={amount(t.profit, cur)} tone={n(t.profit) < 0 ? 'bad' : undefined}
          note={`After ${amount(t.cost_of_goods, cur)} cost of goods, ${change(n(t.profit), n(p.profit))}`} />
        <Stat label="Margin" value={pct(marginNow)} tone={marginNow != null && marginNow < 0 ? 'bad' : marginNow != null && marginNow < below ? 'warn' : undefined} note={marginNote} />
        <Stat label="Refunds" value={amount(t.refunds, cur)} tone={n(t.refunds) > n(p.refunds) ? 'warn' : undefined} note={cap(change(n(t.refunds), n(p.refunds)))} />
      </div>
      {n(t.estimated_orders) > 0 && (
        <p className="muted small" style={{ margin: 0 }}>
          {n(t.estimated_orders) === 1 ? '1 order uses' : `${t.estimated_orders} orders use`} today’s average cost, because its stock hasn’t been taken off the shelf yet.
        </p>
      )}

      <div className={s.grid}>
        <div>
          <BarChart label={weekly ? `Profit per week, last ${data.days} days` : `Profit per day, last ${data.days} days`} fmt={fmt} rows={bars}
            summary={n(t.orders) === 0
              ? <>No sales in the last {data.days} days</>
              : <>Best {weekly ? 'week' : 'day'} <b>{fmt(bestBar ? bestBar.value : 0)}</b>{bestBar ? ` in ${bestBar.label}` : ''}</>} />
          <ul className={s.rows} aria-label="Profit by channel">
            {channels.map((c) => (
              <li key={c.channel}>
                <span>{c.label} <span className="muted small">{amount(c.revenue, cur)} revenue · {n(c.orders) === 1 ? '1 order' : `${n(c.orders)} orders`}</span></span>
                <span className={s.num}>{amount(c.profit, cur)} <span className="muted small">{pct(c.margin_pct)}</span></span>
              </li>
            ))}
          </ul>
        </div>

        <div>
          <h3 className={s.title}>Best earners <Link href="/dashboard/shop/products" className="small">Products</Link></h3>
          {top.length === 0
            ? <EmptyState compact icon="item" title="No sales yet" line="The products that make you the most money show here." />
            : (
              <ul className={s.rows}>
                {top.map((r) => (
                  <li key={r.item_id}>
                    <span><Link href="/dashboard/shop/products">{r.name}</Link> <span className="muted small">{r.quantity} sold · {pct(r.margin_pct)} margin</span></span>
                    <span className={s.num}>{amount(r.profit, cur)}</span>
                  </li>
                ))}
              </ul>
            )}
        </div>

        <div>
          <h3 className={s.title}>Losing money or thin margin <span className="muted small">Under {below}% of the price</span></h3>
          {thin.length === 0
            ? <EmptyState compact tone="done" icon="check" title="Margins look healthy" line={`Every product with a cost keeps at least ${below}% of its price.`} />
            : (
              <ul className={s.rows}>
                {thin.map((r) => (
                  <li key={r.item_id}>
                    <span>
                      <Link href="/dashboard/shop/products">{r.name}</Link>{' '}
                      <span className="muted small">{amount(r.price, cur)} price, {amount(r.avg_cost, cur)} cost · {n(r.sold) === 1 ? '1 sold' : `${n(r.sold)} sold`}</span>
                    </span>
                    <span className={`badge ${r.loss ? 'out' : 'low'}`}>{r.loss ? `Loss ${pct(r.margin_pct)}` : pct(r.margin_pct)}</span>
                  </li>
                ))}
              </ul>
            )}
        </div>
      </div>
      <p className="muted small" style={{ margin: 0 }}>
        Revenue is before tax, after discounts and points, with the shipping you charged. Profit takes off the cost of the goods and the money refunded.
        Card fees and what you pay couriers are not included.
      </p>
    </section>
  );
}
