import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// Small order cost (migration 6680): orders whose margin is smaller than the fixed cost of handling them, by channel and customer,
// with a suggested minimum order value. Owners, admins and accountants only; for anyone else, or before 6680 is applied, nothing is drawn.

type Segment = {
  orders: number; sales: number; avg_order: number; gross_margin_pct: number | null; small_orders: number; losing_orders: number;
  margin_lost: number; min_order_value: number | null;
};
type Channel = Segment & { channel: string };
type Customer = Segment & { customer_id: string | null; customer: string };
type Result = {
  status: 'ok' | 'no_orders' | 'no_cost_data'; currency: string; days: number; handling_cost: number; handling_is_default: boolean;
  default_handling_cost?: number; min_order_value?: number | null; gross_margin_pct?: number; sentence: string;
  totals?: { orders: number; small_orders: number; small_share_pct: number; losing_orders: number; margin_lost: number; cost_known_pct: number; handling_on_small: number };
  channels?: Channel[]; customers?: Customer[];
};

export default function SmallOrderCostCard({ tenant }: { tenant: string }) {
  const [d, setD] = useState<Result | null>(null);
  const [draft, setDraft] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  useEffect(() => {
    let live = true;
    setD(null);
    rpc<Result>('analytics', 'small_order_cost').then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, [tenant]);

  if (!d || d.status !== 'ok' || !d.totals) return null;
  const t = d.totals;
  const m = (v: number | null | undefined) => {
    try { return Number(v || 0).toLocaleString(undefined, { style: 'currency', currency: d.currency, maximumFractionDigits: Math.abs(Number(v || 0)) >= 1000 ? 0 : 2 }); }
    catch { return Number(v || 0).toLocaleString(); }
  };

  const save = async (value: number | null) => {
    setBusy(true); setError('');
    try { setD(await rpc<Result>('analytics', 'soc_set_handling_cost', { p_cost: value })); setDraft(''); }
    catch (err: any) { setError(err.message || 'Could not save the handling cost'); }
    finally { setBusy(false); }
  };
  const parsed = Number(draft);
  const valid = draft.trim() !== '' && Number.isFinite(parsed) && parsed >= 0;
  const rows: (Channel | Customer)[] = [...(d.channels || []).filter((c) => c.losing_orders > 0), ...(d.customers || [])];

  return (
    <section className="card stack" id="small-orders" aria-label="Small order cost">
      <span><NewTag /><span className="muted">Small order cost · last {d.days} days</span></span>
      <strong style={{ fontSize: 24, color: t.losing_orders > 0 ? 'var(--danger, #b42318)' : undefined }}>
        {t.losing_orders > 0 ? `${m(t.margin_lost)} lost on ${t.losing_orders} small orders` : 'No order lost money on handling'}
      </strong>
      <p style={{ margin: 0 }}>{d.sentence}</p>
      <p className="muted" style={{ margin: 0 }}>
        Handling cost per order {m(d.handling_cost)}{d.handling_is_default ? ' (standard figure: set your own below)' : ''}.
        {d.min_order_value != null ? ` Suggested minimum order ${m(d.min_order_value)}.` : ''}
        {t.cost_known_pct < 50 ? ` Only ${t.cost_known_pct}% of sales have a known stock cost, so margins on the rest use your average margin.` : ''}
      </p>
      {rows.length > 0 && (
        <table>
          <thead><tr><th scope="col">Channel or customer</th><th scope="col">Orders</th><th scope="col">Average order</th><th scope="col">Margin</th><th scope="col">Losing orders</th><th scope="col">Margin lost</th><th scope="col">Minimum order</th></tr></thead>
          <tbody>
            {rows.map((r) => (
              <tr key={'channel' in r ? `c:${r.channel}` : `u:${r.customer_id ?? r.customer}`}>
                <th scope="row">{'channel' in r ? r.channel : r.customer}</th>
                <td>{r.orders}</td><td>{m(r.avg_order)}</td><td>{r.gross_margin_pct != null ? `${r.gross_margin_pct}%` : '-'}</td>
                <td>{r.losing_orders}</td><td>{m(r.margin_lost)}</td><td>{r.min_order_value != null ? m(r.min_order_value) : '-'}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      <form className="row no-print" onSubmit={(e) => { e.preventDefault(); if (valid) save(parsed); }}>
        <label className="small">Handling cost per order ({d.currency}){' '}
          <input type="number" min={0} step="0.01" inputMode="decimal" value={draft} placeholder={String(d.handling_cost)} onChange={(e) => setDraft(e.target.value)} />
        </label>
        <button type="submit" disabled={busy || !valid}>{busy ? 'Saving' : 'Save'}</button>
        {!d.handling_is_default && <button type="button" disabled={busy} onClick={() => save(null)}>Use the standard figure</button>}
        <span className="muted small" role="status" aria-live="polite">{error}</span>
      </form>
    </section>
  );
}
