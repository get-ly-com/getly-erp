import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav from '@/components/InventoryNav';
import OrderCombiner from '@/components/OrderCombiner';
import MoqWaste from '@/components/MoqWaste';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Smart Reorder (migration 5341): what to buy before each item's busy month, from the best supplier you've used, and
// the stock that isn't selling with a clear-out price. Ordering drafts POs (one per supplier) for you to check and send.

export default function SmartReorder() {
  return <AppShell><SmartReorderApp /></AppShell>;
}

type Buy = {
  item_id: string; sku: string | null; name: string; quantity: number; stock_pos: number; demand: number;
  peak_month: string | null; peak_pct: number | null; order_by: string | null;
  usual_vendor: string | null; usual_price: number;
  best_vendor_id: string | null; best_vendor: string | null; best_price: number; best_lead_days: number | null; best_reason: string; saving: number;
};
type Slow = { item_id: string; sku: string | null; name: string; on_hand: number; excess: number; price: number; cost: number; last_sale: string | null; tied_up: number; markdown_pct: number; new_price: number; freed: number };
type Plan = { buy: Buy[]; buy_count: number; buy_total: number; saving_total: number; slow: Slow[]; slow_count: number; tied_up_total: number; freed_total: number };

function SmartReorderApp() {
  const account = useAccount();
  const tenant = account?.tenantId || '';
  const [p, setP] = useState<Plan | null>(null);
  const [error, setError] = useState('');
  const [picked, setPicked] = useState<Record<string, boolean>>({});
  const [busy, setBusy] = useState(false);

  const load = useCallback(async () => {
    try {
      const plan = await rpc<Plan>('procure', 'smart_reorder');
      setP(plan);
      setPicked(Object.fromEntries(plan.buy.filter((b) => b.best_vendor_id).map((b) => [b.item_id, true])));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const order = async () => {
    if (!p) return;
    const lines = p.buy.filter((b) => picked[b.item_id] && b.best_vendor_id)
      .map((b) => ({ item_id: b.item_id, vendor_id: b.best_vendor_id, quantity: b.quantity, unit_price: Number(b.best_price).toFixed(4) }));
    if (!lines.length) { toast.error('Tick at least one item with a supplier'); return; }
    setBusy(true);
    try {
      const pos = await rpc<{ id: string; vendor: string; po_number: string }[]>('inventory', 'create_reorder_orders', {
        p_lines: lines, p_expected: new Date(Date.now() + 14 * 86400000).toISOString().slice(0, 10)
      });
      toast.success(`${pos.length} draft purchase order${pos.length === 1 ? '' : 's'} made`, { detail: pos.map((x) => `${x.po_number} ${x.vendor}`).join(', ') + '. Check and send them from Purchase orders.' });
      await load();
    } catch (err: any) { toast.error('Could not make the orders', { detail: err.message }); }
    finally { setBusy(false); }
  };

  const head = (
    <div className="page-head"><div>
      <h1>Smart reorder</h1>
      <p className="muted">What to buy now so you don’t run out in each item’s busy month, from the supplier who charged you least this year, and the stock that isn’t selling with a price that would clear it. Orders are drafts until you send them.</p>
    </div></div>
  );
  if (error) return <div className="stack"><InventoryNav />{head}<ErrorNotice title="Smart reorder didn’t load" message={error} onRetry={load} /></div>;
  if (!p) return <div className="stack"><InventoryNav />{head}<SkeletonTable rows={6} columns={6} /></div>;

  const count = p.buy.filter((b) => picked[b.item_id] && b.best_vendor_id).length;
  return (
    <div className="stack">
      <InventoryNav />
      {head}
      {tenant && <MoqWaste tenant={tenant} />}
      <section className="card stack">
        <div className="row" style={{ justifyContent: 'space-between', flexWrap: 'wrap', gap: 12 }}>
          <div>
            <strong style={{ fontSize: 18 }}>Buy {p.buy_count} item{p.buy_count === 1 ? '' : 's'} for {money(p.buy_total)}</strong>
            {p.saving_total > 0 && <div className="muted">Using the cheapest supplier saves {money(p.saving_total)} against your usual ones.</div>}
          </div>
          {p.buy.length > 0 && <button type="button" className="primary" disabled={busy || !count} onClick={order}>{busy ? 'Making orders…' : `Draft orders for ${count} item${count === 1 ? '' : 's'}`}</button>}
        </div>
        {p.buy.length === 0 ? <EmptyState title="Nothing to buy yet" line="No item needs ordering before its next busy month." /> : (
          <div className="table-wrap"><table>
            <thead><tr><th /><th>Item</th><th>Buy</th><th>Order by</th><th>Supplier</th><th>Price</th><th>Saving</th></tr></thead>
            <tbody>{p.buy.map((b) => (
              <tr key={b.item_id}>
                <td><input type="checkbox" aria-label={`Order ${b.name}`} disabled={!b.best_vendor_id} checked={!!picked[b.item_id]} onChange={(e) => setPicked({ ...picked, [b.item_id]: e.target.checked })} /></td>
                <td>{b.name}{b.sku && <div className="muted small">{b.sku}</div>}</td>
                <td>{b.quantity}<div className="muted small">{b.stock_pos} in stock or on order</div></td>
                <td>{b.order_by ? formatDate(b.order_by) : '—'}{b.peak_month && <div className="muted small">Busy month {new Date(`${b.peak_month}T00:00:00`).toLocaleDateString(undefined, { month: 'short' })}{b.peak_pct ? ` (+${b.peak_pct}%)` : ''}</div>}</td>
                <td>{b.best_vendor || <span className="muted">No supplier yet</span>}<div className="muted small">{b.best_reason}{b.best_lead_days ? `, ${b.best_lead_days} days to arrive` : ''}</div></td>
                <td>{money(b.best_price)}{b.usual_vendor && b.usual_vendor !== b.best_vendor && <div className="muted small">{b.usual_vendor}: {money(b.usual_price)}</div>}</td>
                <td>{b.saving > 0 ? money(b.saving) : '—'}</td>
              </tr>))}</tbody>
          </table></div>
        )}
      </section>

      <OrderCombiner />

      <section className="card stack">
        <strong style={{ fontSize: 18 }}>{p.slow_count} item{p.slow_count === 1 ? '' : 's'} not selling: {money(p.tied_up_total)} tied up</strong>
        <p className="muted" style={{ margin: 0 }}>A lower price that should clear the extra stock, and the cash it would free. Change prices in <Link href="/dashboard/analytics/pricing">Pricing</Link> or on the item.</p>
        {p.slow.length > 0 && (
          <div className="table-wrap"><table>
            <thead><tr><th>Item</th><th>In stock</th><th>Last sold</th><th>Tied up</th><th>Clear-out price</th><th>Frees</th></tr></thead>
            <tbody>{p.slow.slice(0, 50).map((s) => (
              <tr key={s.item_id}>
                <td>{s.name}{s.sku && <div className="muted small">{s.sku}</div>}</td>
                <td>{s.on_hand}<div className="muted small">{s.excess} more than needed</div></td>
                <td>{s.last_sale ? formatDate(s.last_sale) : 'Never'}</td>
                <td>{money(s.tied_up)}</td>
                <td>{money(s.new_price)}<div className="muted small">was {money(s.price)}, {s.markdown_pct}% off</div></td>
                <td>{money(s.freed)}</td>
              </tr>))}</tbody>
          </table></div>
        )}
      </section>
    </div>
  );
}
