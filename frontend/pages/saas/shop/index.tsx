import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import ShopNav, { StatusBadge, amount } from '@/components/ShopNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import s from '@/styles/shop.module.css';

export default function ShopOverview() {
  return <AppShell><OverviewApp /></AppShell>;
}

function OverviewApp() {
  const account = useAccount();
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try {
      setData(await rpc('commerce', 'overview'));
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
      {account?.canEdit && <Link href="/saas/shop/register" className="button primary"><Icon name="money" size={16} /> Open register</Link>}
    </div>
  );

  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="The shop didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={5} columns={4} /></div>;

  const cur = data.currency;
  const today = data.today || {};
  const week: any[] = data.week || [];
  const peak = Math.max(1, ...week.map((d) => Number(d.online) + Number(d.store)));
  const shopUrl = data.shop.slug ? `${typeof window === 'undefined' ? '' : window.location.origin}/shop/${data.shop.slug}` : '';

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
          <Link href="/saas/shop/settings" className="button">Shop settings</Link>
        </div>
      ) : (
        <div className={`card ${s.banner}`}>
          <div className={s.linkBox}>
            <strong>Your shop is open</strong>
            <code>{shopUrl}</code>
          </div>
          <a className="button" href={`/shop/${data.shop.slug}`} target="_blank" rel="noreferrer">View shop <Icon name="external" size={14} /></a>
        </div>
      )}

      <div className="stats">
        <div className="card"><div className="stat-label">Online today</div><div className="stat-value">{amount(today.online_sales, cur)}</div><span className="muted">{today.online_orders === 1 ? '1 order' : `${today.online_orders || 0} orders`}</span></div>
        <div className="card"><div className="stat-label">In store today</div><div className="stat-value">{amount(today.store_sales, cur)}</div><span className="muted">{today.store_sales_count === 1 ? '1 sale' : `${today.store_sales_count || 0} sales`}{Number(data.refunds_today) > 0 ? `, ${amount(data.refunds_today, cur)} refunded` : ''}</span></div>
        <Link href="/saas/shop/orders?status=to_ship" className="card stat-link"><div className="stat-label">Orders to ship</div><div className="stat-value">{data.to_ship}</div><span className="muted">{data.unpaid ? `${data.unpaid} not paid yet` : 'Everything is paid'}</span></Link>
        <Link href="/saas/shop/shifts" className="card stat-link"><div className="stat-label">Register</div><div className="stat-value">{data.shift ? 'Open' : 'Closed'}</div><span className="muted">{data.shift ? `${amount(data.shift.expected_cash, cur)} expected in the drawer` : 'Open it with a float to take sales'}</span></Link>
      </div>

      <div className={s.grid}>
        <section className="card">
          <h3 className={s.title}>Last 14 days <span className={s.legend}><span className={s.lStore}>In store</span><span className={s.lOnline}>Online</span></span></h3>
          <p className="muted small" style={{ margin: '0 0 var(--s-2)' }}>
            {amount(week.reduce((t, d) => t + Number(d.store), 0), cur)} in store and {amount(week.reduce((t, d) => t + Number(d.online), 0), cur)} online over 14 days.
          </p>
          <div className={s.bars} role="img" aria-label={week.map((d) => `${formatDate(d.day)}: ${amount(d.store, cur)} in store, ${amount(d.online, cur)} online`).join('; ')}>
            {week.map((d) => (
              <div key={d.day} className={s.bar} title={`${formatDate(d.day)}: ${amount(d.store, cur)} in store, ${amount(d.online, cur)} online`}>
                <i className={s.store} style={{ height: `${(Number(d.store) / peak) * 100}%` }} />
                <i className={s.online} style={{ height: `${(Number(d.online) / peak) * 100}%` }} />
              </div>
            ))}
          </div>
          <div className={s.barLabels} aria-hidden="true">
            {week.map((d, i) => <span key={d.day}>{i % 2 === 1 ? new Date(`${d.day}T12:00:00`).getDate() : ''}</span>)}
          </div>
        </section>

        <section className="card">
          <h3 className={s.title}>Top products <span className="muted small">Last 30 days, after returns</span></h3>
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
          <h3 className={s.title}>Low stock <Link href="/saas/inventory/reorder" className="small">Reorder</Link></h3>
          {data.low_stock.length === 0
            ? <EmptyState compact tone="done" icon="inventory" title="Shelves look good" line="Nothing you sell is at or under its reorder level." />
            : (
              <ul className={s.rows}>
                {data.low_stock.map((i: any) => (
                  <li key={i.id}>
                    <span>{i.name}{i.online && <span className="muted small"> · online</span>}</span>
                    <span className={`badge ${Number(i.quantity) <= 0 ? 'out' : 'low'}`}>{Number(i.quantity) <= 0 ? 'Out' : `${i.quantity} left`}</span>
                  </li>
                ))}
              </ul>
            )}
        </section>
      </div>

      <section className="card">
        <h3 className={s.title}>Latest orders and sales <Link href="/saas/shop/orders" className="small">See all</Link></h3>
        {data.recent.length === 0
          ? <EmptyState compact icon="invoice" title="No orders yet" line="Take a sale at the register, or share your shop link to get the first online order." />
          : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Order</th><th>Customer</th><th>Where</th><th>Status</th><th className="num">Total</th></tr></thead>
                <tbody>
                  {data.recent.map((o: any) => (
                    <tr key={o.id}>
                      <td><Link href={`/saas/shop/orders?id=${o.id}`}>#{o.number}</Link><div className="muted small">{new Date(o.created_at).toLocaleString()}</div></td>
                      <td>{o.customer_name}</td>
                      <td>{o.channel === 'pos' ? 'In store' : 'Online'}</td>
                      <td><StatusBadge status={o.status} />{!o.paid_at && !['cancelled', 'refunded'].includes(o.status) && <span className="badge unpaid" style={{ marginLeft: 6 }}>Unpaid</span>}</td>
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
