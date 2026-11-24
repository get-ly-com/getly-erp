import { useCallback, useEffect, useState } from 'react';
import Drawer from '@/components/Drawer';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { partnerPost } from '@/lib/partnerApi';
import useSubmit from '@/lib/useSubmit';

// Two-way Shopify stock: Get-ly holds the count. Shopify orders take stock off here (cancelled ones put it back), and
// every stock change here is sent to one Shopify location within a minute.

type Link = { item_id: string; sku: string; name: string; quantity: number; shopify_name: string; last_pushed: number | null;
  last_pushed_at: string | null; waiting: boolean; error: string | null };
type Overview = { connected: boolean; shop?: string; enabled: boolean; location_id: number | null; location_name: string | null; take_orders: boolean;
  links: Link[]; orders: { name: string; lines: number; problems: string | null; applied_at: string; cancelled_at: string | null }[] };
type Match = { locations: { id: number; name: string }[]; matched: any[]; unmatched: { shopify_name: string; sku: string; reason: string }[]; unmatched_count: number; variants: number };

export default function ShopifyStockSync() {
  const [data, setData] = useState<Overview | null>(null);
  const [open, setOpen] = useState(false);
  const [match, setMatch] = useState<Match | null>(null);
  const [location, setLocation] = useState('');
  const [takeOrders, setTakeOrders] = useState(true);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Overview>('planning', 'shopify_stock_overview');
      setData(d); setLocation(d.location_id ? String(d.location_id) : ''); setTakeOrders(d.take_orders);
    } catch (e: any) { setError(e.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const find = () => run(async () => {
    setError('');
    try {
      const m = await partnerPost<Match>('/api/intelligence/shopify-stock', {});
      setMatch(m);
      if (!location && m.locations.length) setLocation(String(m.locations[0].id));
    } catch (e: any) { setError(e.message); }
  });

  const save = (enabled: boolean) => run(async () => {
    setError('');
    try {
      const loc = match?.locations.find((l) => String(l.id) === location);
      const out = await rpc<{ linked: number }>('planning', 'shopify_stock_save', {
        p_data: { enabled, location_id: location, location_name: loc?.name || data?.location_name || '', take_orders: takeOrders },
        p_links: match ? match.matched.map((m) => ({ item_id: m.item_id, variant_id: m.variant_id, inventory_item_id: m.inventory_item_id, shopify_name: m.shopify_name })) : null
      });
      toast.success(enabled ? `Stock sync on for ${out.linked} product${out.linked === 1 ? '' : 's'}` : 'Stock sync paused', { detail: enabled ? 'Shopify gets Get-ly’s counts within a minute.' : undefined });
      setMatch(null);
      await load();
    } catch (e: any) { setError(e.message); }
  });

  if (!data?.connected) return null;
  const errors = data.links.filter((l) => l.error).length;
  const waiting = data.links.filter((l) => l.waiting).length;

  return (
    <>
      <p className="small" style={{ margin: 0 }}>
        <strong>Stock sync:</strong>{' '}
        {data.enabled ? `on, ${data.links.length} products with ${data.location_name || 'your location'}` : 'off'}
        {data.enabled && errors > 0 && <span className="error"> · {errors} not sending</span>}
        {data.enabled && !errors && waiting > 0 && <span className="muted"> · {waiting} sending</span>}
        {' '}<button type="button" className="link small" onClick={() => setOpen(true)}>{data.enabled ? 'Manage' : 'Set up'}</button>
      </p>

      <Drawer open={open} title="Shopify stock sync" subtitle={data.shop} onClose={() => { setOpen(false); setMatch(null); }}>
        <div className="stack">
          <p className="small">Get-ly holds the stock count. Each Shopify order takes its items off stock here, a cancelled order puts them back, and every change in Get-ly is sent to Shopify within a minute. Change stock in Get-ly: an edit in the Shopify admin is overwritten by the next update.</p>
          {error && <p className="error" role="alert">{error}</p>}

          {!match && (
            <div className="row-actions" style={{ flexWrap: 'wrap' }}>
              <button type="button" className="primary small" disabled={busy} onClick={find}>{busy ? 'Reading Shopify…' : data.links.length ? 'Match products again' : 'Match products by SKU'}</button>
              {data.enabled && <button type="button" className="ghost small" disabled={busy} onClick={() => save(false)}>Pause stock sync</button>}
              {!data.enabled && data.links.length > 0 && <button type="button" className="small" disabled={busy} onClick={() => save(true)}>Turn stock sync on</button>}
            </div>
          )}

          {match && (
            <div className="stack">
              <p className="small"><strong>{match.matched.length}</strong> of {match.variants} Shopify products match a Get-ly item by SKU.{match.unmatched_count ? ` ${match.unmatched_count} don’t and stay as they are in Shopify.` : ''}</p>
              <label>Shopify location to keep in step
                <select value={location} onChange={(e) => setLocation(e.target.value)}>
                  {match.locations.map((l) => <option key={l.id} value={l.id}>{l.name}</option>)}
                </select>
              </label>
              <label className="check"><input type="checkbox" checked={takeOrders} onChange={(e) => setTakeOrders(e.target.checked)} /> Take Shopify orders off Get-ly stock</label>
              {match.matched.length > 0 && (
                <div className="table-wrap"><table>
                  <thead><tr><th>Shopify product</th><th>Get-ly item</th><th className="num">Shopify now</th><th className="num">Get-ly</th></tr></thead>
                  <tbody>{match.matched.slice(0, 200).map((m) => (
                    <tr key={m.variant_id}><td>{m.shopify_name}<div className="muted small">{m.sku}</div></td><td>{m.item_name}</td>
                      <td className="num">{m.shopify_quantity ?? '—'}</td><td className="num">{m.quantity}</td></tr>
                  ))}</tbody>
                </table></div>
              )}
              {match.matched.length > 0 && <p className="muted small">When you turn it on, Shopify’s numbers change to Get-ly’s.</p>}
              {match.unmatched.length > 0 && (
                <details><summary className="small">Not matched ({match.unmatched_count})</summary>
                  <ul className="small">{match.unmatched.map((u, i) => <li key={i}>{u.shopify_name}{u.sku ? ` (${u.sku})` : ''}: {u.reason}</li>)}</ul>
                </details>
              )}
              <div className="row-actions">
                <button type="button" className="primary small" disabled={busy || !match.matched.length || !location} onClick={() => save(true)}>Save and turn on</button>
                <button type="button" className="ghost small" onClick={() => setMatch(null)}>Cancel</button>
              </div>
            </div>
          )}

          {!match && data.links.length > 0 && (
            <div className="table-wrap"><table>
              <thead><tr><th>Item</th><th className="num">Get-ly</th><th className="num">Sent to Shopify</th><th>Status</th></tr></thead>
              <tbody>{data.links.map((l) => (
                <tr key={l.item_id}><td>{l.name}<div className="muted small">{l.sku}</div></td><td className="num">{l.quantity}</td>
                  <td className="num">{l.last_pushed ?? '—'}</td>
                  <td className="small">{l.error ? <span className="error">{l.error}</span> : l.waiting ? 'Sending' : l.last_pushed_at ? `In step · ${formatDate(l.last_pushed_at)}` : '—'}</td></tr>
              ))}</tbody>
            </table></div>
          )}

          {data.orders.length > 0 && (
            <div>
              <h3 className="small" style={{ margin: '8px 0 4px' }}>Recent Shopify orders</h3>
              <ul className="small" style={{ margin: 0 }}>{data.orders.map((o, i) => (
                <li key={i}>{o.name}: {o.lines} item{o.lines === 1 ? '' : 's'} taken off stock{o.cancelled_at ? ', put back (cancelled)' : ''} · {formatDate(o.applied_at)}
                  {o.problems && <div className="error">{o.problems}</div>}</li>
              ))}</ul>
            </div>
          )}
        </div>
      </Drawer>
    </>
  );
}
