import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import shopCss from '@/styles/shop.module.css';
import Stat from '@/components/ui/Stat';
import ShopNav, { Attention, amount } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function ShopAbandoned() {
  return <AppShell><AbandonedApp /></AppShell>;
}

type Cart = {
  id: string; email: string; name: string | null; summary: string | null; items: number; currency: string; total: number;
  status: 'open' | 'emailed' | 'recovered' | 'completed' | 'expired'; emailed_at: string | null; clicked_at: string | null;
  order_number: number | null; order_total: number | null; created_at: string; updated_at: string;
  email_status: string | null; opened_at: string | null; email_error: string | null;
};
type Settings = { abandoned_on: boolean; abandoned_hours: number; abandoned_subject: string | null; abandoned_message: string | null };
type Data = {
  settings: Settings; currency: string | null; email_connected: boolean; is_demo: boolean;
  stats: { carts: number; open: number; emailed: number; clicked: number; recovered: number; recovered_revenue: number; abandoned_value: number; completed: number };
  carts: Cart[];
};

const STATUS: Record<Cart['status'], [string, string]> = {
  open: ['pending', 'Waiting'],
  emailed: ['due', 'Reminder sent'],
  recovered: ['paid', 'Recovered'],
  completed: ['delivered', 'Bought, no reminder needed'],
  expired: ['void', 'Closed']
};
const when = (value?: string | null) =>
  value ? new Date(value).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }) : '';

function AbandonedApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<Data | null>(null);
  const [filter, setFilter] = useState('');
  const [error, setError] = useState('');
  const [form, setForm] = useState({ abandoned_on: true, abandoned_hours: '4', abandoned_subject: '', abandoned_message: '' });
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Data>('commerce', 'abandoned_overview', { p_status: filter || null });
      setData(d);
      setForm({ abandoned_on: d.settings.abandoned_on, abandoned_hours: String(d.settings.abandoned_hours), abandoned_subject: d.settings.abandoned_subject || '', abandoned_message: d.settings.abandoned_message || '' });
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [filter]);
  useEffect(() => { load(); }, [load]);

  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('commerce', 'save_growth_settings', { p_data: { ...form, abandoned_hours: Number(form.abandoned_hours) } });
        toast.success('Saved', { detail: form.abandoned_on ? `Reminders go out ${form.abandoned_hours} hours after a cart is left.` : 'Cart reminders are off.' });
        load();
      } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
    });
  };

  const head = (
    <div className="page-head">
      <div>
        <h1>Abandoned carts</h1>
        <p className="muted">When a shopper gives their email at checkout and leaves, we email them a link back to their cart.</p>
      </div>
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Carts didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={5} columns={5} /></div>;

  const cur = data.currency || undefined;
  const s = data.stats;
  const rate = s.emailed ? Math.round((s.recovered / s.emailed) * 1000) / 10 : 0;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      {data.is_demo && <p className="notice">This is the demo shop, so reminders are never sent.</p>}
      {!data.is_demo && !data.email_connected && <p className="notice">Email sending isn’t connected yet, so reminders wait until it is. <Link href="/dashboard/marketing/settings">See what’s needed</Link></p>}

      <Attention clear="No cart is waiting for a reminder." items={[
        !data.is_demo && !data.email_connected && s.open > 0 && { label: `${s.open} ${s.open === 1 ? 'cart is' : 'carts are'} waiting because email isn’t connected`, href: '/dashboard/marketing/settings', cta: 'Connect', tone: 'danger' },
        (data.is_demo || data.email_connected) && s.open > 0 && { label: `${s.open} ${s.open === 1 ? 'cart' : 'carts'} worth ${amount(s.abandoned_value, cur)} will get a reminder`, onClick: () => setFilter('open'), cta: 'Show', tone: 'warn' }
      ]} />
      <div className="stats">
        <Stat label="Recovered revenue" value={amount(s.recovered_revenue, cur)} tone={s.recovered > 0 ? 'good' : undefined} note={`${s.recovered} ${s.recovered === 1 ? 'order' : 'orders'} after a reminder, last 90 days`} />
        <Stat label="Recovery rate" value={s.emailed ? `${rate}%` : '-'} note={`of ${s.emailed} reminders sent`} />
        <Stat label="Clicked the link" value={s.clicked} />
        <Stat label="Left in carts" value={amount(s.abandoned_value, cur)} tone={s.open > 0 ? 'warn' : undefined} note={`${s.open} waiting for a reminder`} />
      </div>

      <section className="card">
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 12, flexWrap: 'wrap' }}>
          <h2 style={{ margin: 0, fontSize: 18 }}>Carts</h2>
          <select value={filter} onChange={(e) => setFilter(e.target.value)} aria-label="Show">
            <option value="">All carts</option>
            <option value="open">Waiting</option>
            <option value="emailed">Reminder sent</option>
            <option value="recovered">Recovered</option>
            <option value="completed">Bought without a reminder</option>
            <option value="expired">Closed</option>
          </select>
        </div>
        {data.carts.length === 0 ? (
          <EmptyState icon="cart" title="No saved carts yet" compact
            line="A cart is saved when a shopper types their email at checkout and ticks “Email me a link to my cart”." />
        ) : (
          <div className={`table-wrap ${shopCss.hide2} ${shopCss.hide5} ${shopCss.hide6}`}>
            <table>
              <thead><tr><th>Shopper</th><th>Cart</th><th className="num">Value</th><th>Status</th><th>Reminder</th><th>Last seen</th></tr></thead>
              <tbody>
                {data.carts.map((c) => {
                  const [tone, label] = STATUS[c.status];
                  return (
                    <tr key={c.id}>
                      <td className="wrap">{c.name && <strong>{c.name}<br /></strong>}<span className="small">{c.email}</span></td>
                      <td className="wrap small" style={{ whiteSpace: 'pre-line' }}>{c.summary}</td>
                      <td className="num">{amount(c.total, c.currency)}</td>
                      <td>
                        <span className={`badge ${tone}`}>{label}</span>
                        {c.order_number && <div className="small"><Link href="/dashboard/shop/orders">Order #{c.order_number}</Link> · {amount(c.order_total, c.currency)}</div>}
                      </td>
                      <td className="small">
                        {c.emailed_at ? <>
                          Sent {when(c.emailed_at)}
                          {c.email_status === 'failed' || c.email_status === 'skipped' ? <div className="error small">{c.email_error || 'Not sent'}</div>
                            : <div className="muted">{c.clicked_at ? 'Clicked' : c.opened_at ? 'Opened' : c.email_status === 'queued' || c.email_status === 'sending' ? 'On its way' : 'Not opened yet'}</div>}
                        </> : <span className="muted">{c.status === 'open' ? `After ${data.settings.abandoned_hours} hours` : '-'}</span>}
                      </td>
                      <td className="small">{when(c.updated_at)}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </section>

      <section className="card">
        <h2 style={{ marginTop: 0, fontSize: 18 }}>Reminder email</h2>
        <form onSubmit={save}>
          <fieldset disabled={!canEdit || busy} style={{ border: 0, padding: 0, margin: 0 }}>
            <div className="form-grid">
              <label style={{ gridColumn: '1 / -1', flexDirection: 'row', alignItems: 'center', gap: 8, display: 'flex' }}>
                <input type="checkbox" checked={form.abandoned_on} onChange={(e) => setForm({ ...form, abandoned_on: e.target.checked })} /> Send cart reminders
              </label>
              <label>Send after (hours)<input type="number" min={1} max={72} value={form.abandoned_hours} onChange={(e) => setForm({ ...form, abandoned_hours: e.target.value })} /></label>
              <label>Subject<input maxLength={150} value={form.abandoned_subject} onChange={(e) => setForm({ ...form, abandoned_subject: e.target.value })} placeholder="You left something in your cart" /></label>
              <label style={{ gridColumn: '1 / -1' }}>Message
                <textarea rows={4} maxLength={1000} value={form.abandoned_message} onChange={(e) => setForm({ ...form, abandoned_message: e.target.value })}
                  placeholder="Hi {{first_name}}, you didn’t quite finish checking out. We saved your cart, so you can pick up where you left off." />
                <span className="muted small">Leave empty for our friendly default. {'{{first_name}}'} greets each shopper. The cart, a button back to it and an unsubscribe link are added for you.</span>
              </label>
            </div>
          </fieldset>
          {canEdit && <div className="form-actions"><button className="primary" disabled={busy}>Save</button></div>}
        </form>
        <p className="muted small">One reminder per cart, only to shoppers who ticked the box, never to anyone who unsubscribed from your emails. Carts close after 30 days.</p>
      </section>
    </div>
  );
}
