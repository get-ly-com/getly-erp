import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import ShopNav, { Attention, amount } from '@/components/ShopNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

// Shop > Sales and pre-orders: was/now sale prices with start and end dates, pre-orders for sold-out products,
// back-in-stock alerts shoppers asked for, and how many shoppers saved each product. All of it is web shop only:
// the register and invoices keep the Inventory price. Pre-order lines take stock when they are released here,
// or automatically when the order is marked shipped.
export default function ShopOffers() {
  return <AppShell><OffersApp /></AppShell>;
}

type Product = {
  item_id: string; name: string; sku: string | null; price: number; quantity: number; online: boolean; has_options: boolean; kit: boolean;
  sale_kind: 'price' | 'percent' | null; sale_value: number | null; sale_starts_at: string | null; sale_ends_at: string | null; sale_live: boolean; now_price: number;
  preorder: boolean; preorder_limit: number | null; preorder_ships_on: string | null; preorder_note: string | null;
  open_preorders: number; alerts: number; wished: number;
  subscribe: boolean; subscribe_discount: number; subscribe_every: string[]; subscribers: number;
};
type ShopSub = { id: string; number: number; order_number: number; customer: string; email: string; every: string; status: string; next: string | null; mrr: number };
// Delivery repeats a shopper can pick (1540)
const EVERY: [string, string][] = [['week:1', 'Every week'], ['week:2', 'Every 2 weeks'], ['week:4', 'Every 4 weeks'], ['month:1', 'Every month'], ['month:2', 'Every 2 months'], ['month:3', 'Every 3 months']];
type Preorder = {
  id: string; order_id: string; number: number; customer: string; email: string; order_status: string; name: string; item_id: string; quantity: number;
  ships_on: string | null; status: 'open' | 'released' | 'cancelled'; in_stock: number; can_release: boolean; created_at: string; released_at: string | null;
};
type Alert = { id: string; item_id: string; name: string; email: string; status: 'waiting' | 'sent' | 'cancelled'; in_stock: number; created_at: string; sent_at: string | null };
type Data = { currency: string; shop: { slug: string | null; enabled: boolean }; email_connected: boolean; products: Product[]; preorders: Preorder[]; alerts: Alert[]; wishlists: number; subscriptions: ShopSub[] };
type Tab = 'sales' | 'preorders' | 'subscriptions' | 'alerts';

const day = (d: string | null) => (d ? new Date(d.length === 10 ? `${d}T12:00:00` : d).toLocaleDateString() : '');
const when = (d: string | null) => (d ? new Date(d).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : '');
// datetime-local needs local time without a zone
const localInput = (d: string | null) => {
  if (!d) return '';
  const t = new Date(d);
  const pad = (n: number) => String(n).padStart(2, '0');
  return `${t.getFullYear()}-${pad(t.getMonth() + 1)}-${pad(t.getDate())}T${pad(t.getHours())}:${pad(t.getMinutes())}`;
};
const saleState = (p: Product) => {
  if (!p.sale_kind) return null;
  if (p.sale_live) return ['paid', 'On sale'] as const;
  if (p.sale_starts_at && new Date(p.sale_starts_at) > new Date()) return ['pending', `Starts ${day(p.sale_starts_at)}`] as const;
  return ['void', 'Ended'] as const;
};

function OffersApp() {
  const account = useAccount();
  const canManage = !!account?.isManager;
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('sales');
  const [search, setSearch] = useState('');
  const [editing, setEditing] = useState<Product | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setData(await rpc('commerce', 'offers_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const release = (p: Preorder) => run(async () => {
    try {
      await rpc('commerce', 'release_preorder', { p_id: p.id });
      toast.success('Pre-order released', { detail: `${p.quantity} x ${p.name} for order #${p.number} came out of stock. Pack and ship it as usual.` });
      load();
    } catch (err: any) {
      toast.error('That didn’t release', { detail: err.message });
    }
  });
  const cancelAlert = (a: Alert) => run(async () => {
    try {
      await rpc('commerce', 'cancel_stock_alert', { p_id: a.id });
      toast.success('Alert cancelled', { detail: a.email });
      load();
    } catch (err: any) {
      toast.error('That didn’t cancel', { detail: err.message });
    }
  });

  const terms = search.trim().toLowerCase();
  const products = useMemo(() => (data?.products || []).filter((p) => !terms || `${p.name} ${p.sku || ''}`.toLowerCase().includes(terms)), [data, terms]);
  const head = (
    <div className="page-head">
      <div>
        <h1>Sales, pre-orders and subscriptions</h1>
        <p className="muted">Put web shop products on sale for a set time, take pre-orders when they sell out, sell on subscribe and save, and see who is waiting for stock.</p>
      </div>
      {data?.shop.slug && data.shop.enabled && <Link href={`/shop/${data.shop.slug}`} className="button" target="_blank" rel="noopener noreferrer">Open the web shop</Link>}
    </div>
  );

  if (error && !data) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Sales and pre-orders didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonStats /><SkeletonTable rows={5} columns={6} /></div>;

  const cur = data.currency;
  const live = data.products.filter((p) => p.sale_live);
  const open = data.preorders.filter((p) => p.status === 'open');
  const ready = open.filter((p) => p.can_release);
  const waiting = data.alerts.filter((a) => a.status === 'waiting');
  const subs = data.subscriptions || [];
  const liveSubs = subs.filter((x) => ['active', 'trial', 'past_due'].includes(x.status));
  const endingSoon = live.filter((p) => p.sale_ends_at && new Date(p.sale_ends_at).getTime() - Date.now() < 3 * 86400000);
  const overdue = open.filter((p) => p.ships_on && new Date(`${p.ships_on}T23:59:59`) < new Date());

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <Attention clear="Nothing is waiting on you." items={[
        ready.length > 0 && { label: `${ready.length} ${ready.length === 1 ? 'pre-order has' : 'pre-orders have'} stock now and can be released`, onClick: () => setTab('preorders'), cta: 'Show' },
        overdue.length > 0 && { label: `${overdue.length} ${overdue.length === 1 ? 'pre-order is' : 'pre-orders are'} past the ship date you gave`, onClick: () => setTab('preorders'), cta: 'Show', tone: 'danger' },
        endingSoon.length > 0 && { label: `${endingSoon.length} ${endingSoon.length === 1 ? 'sale ends' : 'sales end'} in the next 3 days`, onClick: () => setTab('sales'), cta: 'Show' },
        waiting.length > 0 && !data.email_connected && { label: 'Shoppers are waiting for back-in-stock emails, but no email sender is connected', href: '/dashboard/marketing/settings', cta: 'Set up email', tone: 'warn' }
      ]} />
      <div className="stats">
        <Stat label="On sale now" value={live.length} note={endingSoon.length ? `${endingSoon.length} ending soon` : 'Web shop prices'} />
        <Stat label="Open pre-orders" value={open.reduce((n, p) => n + p.quantity, 0)} tone={ready.length ? 'warn' : undefined} note={`${open.length} ${open.length === 1 ? 'order line' : 'order lines'}`} />
        <Stat label="Waiting for stock" value={waiting.length} note={waiting.length ? 'Emailed when it is back' : 'No alerts waiting'} />
        <Stat label="Subscribers" value={liveSubs.length} note={liveSubs.length ? `${amount(liveSubs.reduce((n, x) => n + Number(x.mrr || 0), 0), cur)} a month` : 'Subscribe and save'} />
        <Stat label="Saved lists" value={data.wishlists} note="Shoppers who saved items, 180 days" />
      </div>
      <Segmented label="Section" value={tab} onChange={(v) => setTab(v as Tab)}
        options={[{ value: 'sales', label: 'Products' }, { value: 'preorders', label: `Pre-orders${open.length ? ` (${open.length})` : ''}` }, { value: 'subscriptions', label: `Subscriptions${liveSubs.length ? ` (${liveSubs.length})` : ''}` }, { value: 'alerts', label: `Back in stock${waiting.length ? ` (${waiting.length})` : ''}` }]} />

      {tab === 'sales' && (
        <section className="card stack">
          <input type="search" placeholder="Search products" aria-label="Search products" value={search} onChange={(e) => setSearch(e.target.value)} maxLength={80} />
          {data.products.length === 0 ? (
            <EmptyState icon="item" title="No web shop products yet" line="Add products to the shop first, then set sale prices and pre-orders here." action={{ label: 'Go to products', href: '/dashboard/shop/products' }} />
          ) : products.length === 0 ? <p className="muted" style={{ margin: 0 }}>Nothing matches that search.</p> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Product</th><th className="num">Price</th><th>Sale</th><th className={s.hidePhone}>Pre-orders</th><th className={s.hidePhone}>Subscribe</th><th className={`num ${s.hidePhone}`}>In stock</th><th className={`num ${s.hidePhone}`}>Waiting</th><th className={`num ${s.hidePhone}`}>Saved</th>{canManage && <th />}</tr></thead>
                <tbody>
                  {products.map((p) => {
                    const st = saleState(p);
                    return (
                      <tr key={p.item_id}>
                        <td>{p.name}{p.sku ? <span className="muted small"> · {p.sku}</span> : ''}{!p.online && <span className="badge void"> Hidden</span>}{p.has_options && <span className="muted small"> · has options</span>}</td>
                        <td className="num">
                          {p.sale_live && Number(p.now_price) < Number(p.price)
                            ? <><strong>{amount(p.now_price, cur)}</strong> <s className="muted small">{amount(p.price, cur)}</s></>
                            : amount(p.price, cur)}
                        </td>
                        <td>
                          {st ? <span className={`badge ${st[0]}`}>{st[1]}</span> : <span className="muted small">None</span>}
                          {p.sale_kind && <span className="muted small"> {p.sale_kind === 'percent' ? `${Number(p.sale_value)}% off` : amount(p.sale_value || 0, cur)}{p.sale_ends_at ? `, until ${day(p.sale_ends_at)}` : ''}</span>}
                        </td>
                        <td className={s.hidePhone}>
                          {p.preorder ? <><span className="badge pending">On</span><span className="muted small"> {p.open_preorders} taken{p.preorder_limit ? ` of ${p.preorder_limit}` : ''}{p.preorder_ships_on ? `, ships ${day(p.preorder_ships_on)}` : ''}</span></> : <span className="muted small">Off</span>}
                        </td>
                        <td className={s.hidePhone}>
                          {p.subscribe ? <><span className="badge paid">On</span><span className="muted small"> {Number(p.subscribe_discount) > 0 ? `${Number(p.subscribe_discount)}% off` : 'no discount'}{p.subscribers ? `, ${p.subscribers} subscribed` : ''}</span></> : <span className="muted small">Off</span>}
                        </td>
                        <td className={`num ${s.hidePhone}`}>{p.kit ? 'Kit' : p.quantity}</td>
                        <td className={`num ${s.hidePhone}`}>{p.alerts || ''}</td>
                        <td className={`num ${s.hidePhone}`}>{p.wished || ''}</td>
                        {canManage && <td className="num"><button type="button" className="small" onClick={() => setEditing(p)}>Edit</button></td>}
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
          <p className="muted small" style={{ margin: 0 }}>Sale prices show on the web shop with the normal price struck through. The register and invoices keep the Inventory price; use a discount there.</p>
        </section>
      )}

      {tab === 'preorders' && (
        <section className="card stack">
          {data.preorders.length === 0 ? (
            <EmptyState icon="shop" title="No pre-orders yet" line="Turn on pre-orders for a product on the Products tab. When it sells out, shoppers can still order it and you send it when stock arrives." />
          ) : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Order</th><th>Item</th><th className="num">Qty</th><th className={s.hidePhone}>Ships</th><th className={`num ${s.hidePhone}`}>In stock</th><th>Status</th>{canEdit && <th />}</tr></thead>
                <tbody>
                  {data.preorders.map((p) => (
                    <tr key={p.id}>
                      <td><Link href={`/dashboard/shop/orders?id=${p.order_id}`}>#{p.number}</Link><div className="muted small">{p.customer}</div></td>
                      <td>{p.name}</td>
                      <td className="num">{p.quantity}</td>
                      <td className={s.hidePhone}>{p.ships_on ? day(p.ships_on) : 'When it arrives'}</td>
                      <td className={`num ${s.hidePhone}`}>{p.in_stock}</td>
                      <td>
                        {p.status === 'open' ? (p.can_release ? <span className="badge paid">Stock is in</span> : <span className="badge pending">Waiting for stock</span>)
                          : p.status === 'released' ? <span className="badge delivered">Released {day(p.released_at)}</span> : <span className="badge cancelled">Cancelled</span>}
                      </td>
                      {canEdit && <td className="num">{p.status === 'open' && <button type="button" className="small primary" disabled={busy || !p.can_release} onClick={() => release(p)} title={p.can_release ? 'Take the stock for this order now' : 'Receive the stock first'}>Release</button>}</td>}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          <p className="muted small" style={{ margin: 0 }}>Releasing takes the stock for that order. Marking the order shipped releases its pre-orders too, and stops if the stock is not in yet. Cancelling or refunding the order cancels them.</p>
        </section>
      )}

      {tab === 'subscriptions' && (
        <section className="card stack">
          {subs.length === 0 ? (
            <EmptyState icon="shop" title="No shop subscriptions yet" line="Turn on subscribe and save for a product on the Products tab. Shoppers pick a repeat, the first order goes through as usual, and every repeat after that lands in Orders to pack." />
          ) : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Subscription</th><th>Customer</th><th>Repeat</th><th className={s.hidePhone}>Next</th><th className="num">A month</th><th>Status</th></tr></thead>
                <tbody>
                  {subs.map((x) => (
                    <tr key={x.id}>
                      <td><Link href={`/dashboard/subscriptions/${x.id}`}>#{x.number}</Link><div className="muted small">from order #{x.order_number}</div></td>
                      <td>{x.customer}<div className="muted small">{x.email}</div></td>
                      <td>{x.every}</td>
                      <td className={s.hidePhone}>{day(x.next)}</td>
                      <td className="num">{amount(x.mrr || 0, cur)}</td>
                      <td><span className={`badge ${x.status === 'active' ? 'paid' : x.status === 'past_due' ? 'overdue' : x.status === 'paused' ? 'pending' : 'void'}`}>{x.status.replace('_', ' ')}</span></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          <p className="muted small" style={{ margin: 0 }}>These run in Subscriptions like any other: billing raises each repeat's invoice on the date, and the repeat shows up in Shop orders to pack and ship. Shoppers can cancel from the link on their order confirmation.</p>
        </section>
      )}

      {tab === 'alerts' && (
        <section className="card stack">
          {!data.email_connected && waiting.length > 0 && <p className="notice" style={{ margin: 0 }}>No email sender is connected, so these emails wait until one is.</p>}
          {data.alerts.length === 0 ? (
            <EmptyState icon="bell" title="Nobody is waiting for stock" line="When a product sells out, shoppers can leave their email on it. They get one email when it is back." />
          ) : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Item</th><th>Email</th><th className={`num ${s.hidePhone}`}>In stock</th><th className={s.hidePhone}>Asked</th><th>Status</th>{canEdit && <th />}</tr></thead>
                <tbody>
                  {data.alerts.map((a) => (
                    <tr key={a.id}>
                      <td>{a.name}</td>
                      <td>{a.email}</td>
                      <td className={`num ${s.hidePhone}`}>{a.in_stock}</td>
                      <td className={s.hidePhone}>{when(a.created_at)}</td>
                      <td>{a.status === 'waiting' ? <span className="badge pending">Waiting</span> : a.status === 'sent' ? <span className="badge paid">Emailed {day(a.sent_at)}</span> : <span className="badge void">Cancelled</span>}</td>
                      {canEdit && <td className="num">{a.status === 'waiting' && <button type="button" className="small" disabled={busy} onClick={() => cancelAlert(a)}>Cancel</button>}</td>}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          <p className="muted small" style={{ margin: 0 }}>Emails go out within about 10 minutes of stock arriving. Shoppers who unsubscribed are skipped. Alerts close after 180 days.</p>
        </section>
      )}

      {editing && <OfferForm product={editing} currency={cur} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
    </div>
  );
}

function OfferForm({ product, currency, onClose, onSaved }: { product: Product; currency: string; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    sale_kind: product.sale_kind || '', sale_value: product.sale_value == null ? '' : String(product.sale_value),
    sale_starts_at: localInput(product.sale_starts_at), sale_ends_at: localInput(product.sale_ends_at),
    preorder: product.preorder, preorder_limit: product.preorder_limit == null ? '' : String(product.preorder_limit),
    preorder_ships_on: product.preorder_ships_on || '', preorder_note: product.preorder_note || '',
    subscribe: !!product.subscribe, subscribe_discount: product.subscribe ? String(Number(product.subscribe_discount)) : '10'
  });
  const [every, setEvery] = useState<string[]>(product.subscribe && product.subscribe_every?.length ? product.subscribe_every : ['month:1', 'month:2']);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: keyof typeof form, value: string | boolean) => setForm((f) => ({ ...f, [key]: value }));
  const subPct = Number(form.subscribe_discount) || 0;
  const value = Number(form.sale_value);
  const preview = form.sale_kind === 'percent' && value > 0 ? Math.round(Number(product.price) * (100 - value)) / 100
    : form.sale_kind === 'price' && value > 0 ? value : null;
  const save = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        await rpc('commerce', 'save_product_offer', { p_item: product.item_id, p_data: {
          sale_kind: form.sale_kind || null, sale_value: form.sale_kind ? Number(form.sale_value) || null : null,
          sale_starts_at: form.sale_kind && form.sale_starts_at ? new Date(form.sale_starts_at).toISOString() : null,
          sale_ends_at: form.sale_kind && form.sale_ends_at ? new Date(form.sale_ends_at).toISOString() : null,
          preorder: form.preorder, preorder_limit: form.preorder && form.preorder_limit ? Number(form.preorder_limit) : null,
          preorder_ships_on: form.preorder ? form.preorder_ships_on || null : null, preorder_note: form.preorder ? form.preorder_note : null
        } });
        if (form.subscribe || product.subscribe) {
          await rpc('commerce', 'save_product_subscribe', { p_item: product.item_id, p_data: {
            subscribe: form.subscribe, subscribe_discount: form.subscribe ? subPct : 0, subscribe_every: EVERY.map((x) => x[0]).filter((k) => every.includes(k))
          } });
        }
        toast.success('Saved', { detail: product.name });
        onSaved();
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };
  return (
    <Modal title={product.name} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <fieldset className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
          <legend style={{ fontWeight: 600 }}>Sale price</legend>
          <p className="muted small" style={{ margin: 0 }}>Normal price {amount(product.price, currency)}.{product.has_options ? ' A percent off covers every option. A sale price is the most any option costs.' : ''}</p>
          <div className="form-grid">
            <label>Sale
              <select value={form.sale_kind} onChange={(e) => set('sale_kind', e.target.value)}>
                <option value="">No sale</option>
                <option value="percent">Percent off</option>
                <option value="price">Sale price</option>
              </select>
            </label>
            {form.sale_kind && (
              <label>{form.sale_kind === 'percent' ? 'Percent off (1 to 90)' : `Sale price (${currency})`}
                <input type="number" required min={form.sale_kind === 'percent' ? 1 : 0.01} max={form.sale_kind === 'percent' ? 90 : undefined} step={form.sale_kind === 'percent' ? 1 : 0.01}
                  value={form.sale_value} onChange={(e) => set('sale_value', e.target.value)} />
              </label>
            )}
            {form.sale_kind && <label>Starts<input type="datetime-local" value={form.sale_starts_at} onChange={(e) => set('sale_starts_at', e.target.value)} /><span className="muted small">Empty starts now</span></label>}
            {form.sale_kind && <label>Ends<input type="datetime-local" value={form.sale_ends_at} onChange={(e) => set('sale_ends_at', e.target.value)} /><span className="muted small">Empty runs until you stop it</span></label>}
          </div>
          {preview != null && !product.has_options && <p className="small" style={{ margin: 0 }}>Shoppers see <strong>{amount(preview, currency)}</strong> with <s>{amount(product.price, currency)}</s> struck through.</p>}
        </fieldset>
        <fieldset className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
          <legend style={{ fontWeight: 600 }}>Pre-orders</legend>
          {product.kit ? <p className="muted small" style={{ margin: 0 }}>Kits cannot be pre-ordered. Turn it on for the items in the kit instead.</p> : (
            <>
              <label style={{ flexDirection: 'row', alignItems: 'center', gap: 8 }}>
                <input type="checkbox" checked={form.preorder} onChange={(e) => set('preorder', e.target.checked)} style={{ width: 'auto' }} /> Take pre-orders when it is sold out
              </label>
              {form.preorder && (
                <div className="form-grid">
                  <label>Most pre-orders<input type="number" min={1} max={100000} value={form.preorder_limit} onChange={(e) => set('preorder_limit', e.target.value)} placeholder="No limit" /></label>
                  <label>Expected to ship<input type="date" value={form.preorder_ships_on} onChange={(e) => set('preorder_ships_on', e.target.value)} /></label>
                  <label style={{ gridColumn: '1 / -1' }}>Note for shoppers<input maxLength={200} value={form.preorder_note} onChange={(e) => set('preorder_note', e.target.value)} placeholder="Optional, for example New stock lands mid December" /></label>
                </div>
              )}
              <p className="muted small" style={{ margin: 0 }}>Stock that comes in is kept for open pre-orders first. A pre-order line takes stock when you release it or ship the order.</p>
            </>
          )}
        </fieldset>
        <fieldset className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
          <legend style={{ fontWeight: 600 }}>Subscribe and save</legend>
          {product.kit ? <p className="muted small" style={{ margin: 0 }}>Kits cannot be sold on subscription yet.</p> : (
            <>
              <label style={{ flexDirection: 'row', alignItems: 'center', gap: 8 }}>
                <input type="checkbox" checked={form.subscribe} onChange={(e) => set('subscribe', e.target.checked)} style={{ width: 'auto' }} /> Let shoppers get it on a repeat delivery
              </label>
              {form.subscribe && (
                <>
                  <div className="form-grid">
                    <label>Subscribe discount (0 to 50%)<input type="number" min={0} max={50} step={0.5} value={form.subscribe_discount} onChange={(e) => set('subscribe_discount', e.target.value)} /></label>
                  </div>
                  <div role="group" aria-label="Repeats shoppers can pick" style={{ display: 'flex', flexWrap: 'wrap', gap: '6px 16px' }}>
                    {EVERY.map(([k, label]) => (
                      <label key={k} style={{ flexDirection: 'row', alignItems: 'center', gap: 6 }}>
                        <input type="checkbox" style={{ width: 'auto' }} checked={every.includes(k)} onChange={(e) => setEvery((cur) => (e.target.checked ? [...cur, k] : cur.filter((x) => x !== k)))} /> {label}
                      </label>
                    ))}
                  </div>
                  {!product.has_options && <p className="small" style={{ margin: 0 }}>Subscribers pay <strong>{amount(Math.round(Number(product.now_price ?? product.price) * (100 - subPct)) / 100, currency)}</strong> a delivery{subPct > 0 ? <> instead of {amount(product.now_price ?? product.price, currency)}</> : null}.</p>}
                </>
              )}
              <p className="muted small" style={{ margin: 0 }}>The first order goes through as usual. Each repeat after that is billed in Subscriptions and lands in Shop orders to pack.</p>
            </>
          )}
        </fieldset>
        {problem && <p className="error" style={{ margin: 0 }}>{problem}</p>}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
      </form>
    </Modal>
  );
}
