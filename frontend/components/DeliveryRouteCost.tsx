import NewTag from '@/components/NewTag';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { amount } from '@/components/ShopNav';
import { toast } from '@/components/Toast';

// Delivery route cost (migration 6270): what delivery costs per order and per area against the delivery fee charged.
// Owners, admins and accountants only; for anyone else, or before 6270 is applied, nothing is drawn.
// Real courier fees come from the shipments page; where none is recorded the owner's default (or the average real fee) is used and the card says so.

type Area = {
  area: string; akey: string; orders: number; real_cost_orders: number; free_orders: number; fee_charged: number; delivery_cost: number;
  gap: number; gap_per_order: number; cost_per_order: number; fee_per_order: number; suggested_fee: number | null;
  verdict: 'loses' | 'thin' | 'covers' | 'few';
};
type Threshold = {
  free_over: number | null; free_orders: number; free_cost: number; free_cost_per_order: number; free_basket_avg: number;
  free_cost_pct_of_basket: number | null; paid_orders: number; just_over_orders: number | null;
};
type Cost = {
  currency: string; days: number; status: 'ok' | 'no_orders' | 'needs_cost'; cost_basis: 'actual' | 'mixed' | 'estimated' | 'none';
  sentence: string; loss_areas: number; areas: Area[]; threshold: Threshold;
  totals: { orders: number; orders_actual: number; orders_unknown: number; orders_other_currency: number; fee_charged: number; delivery_cost: number; gap: number; cost_per_order: number | null; min_orders_for_verdict: number };
  defaults: { shop: number | null; average_real_fee: number | null; areas: { area: string; cost: number }[] };
};

const VERDICT: Record<Area['verdict'], string> = { loses: 'Loses money', thin: 'Barely covers it', covers: 'Covers it', few: 'Too few orders' };

export default function DeliveryRouteCost({ tenant, canEdit }: { tenant: string; canEdit: boolean }) {
  const [c, setC] = useState<Cost | null>(null);
  const [shopCost, setShopCost] = useState('');
  const [areaName, setAreaName] = useState('');
  const [areaCost, setAreaCost] = useState('');
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    let live = true;
    setC(null);
    rpc<Cost>('analytics', 'delivery_cost', { p_days: 90 }).then((d) => live && setC(d)).catch(() => live && setC(null));
    return () => { live = false; };
  }, [tenant]);

  const save = useCallback(async (area: string, cost: string) => {
    const value = cost.trim() === '' ? null : Number(cost);
    if (value !== null && (!Number.isFinite(value) || value < 0)) { toast.error('Enter a cost of 0 or more'); return; }
    setSaving(true);
    try {
      await rpc('analytics', 'delivery_cost_default_save', { p_area: area, p_cost: value });
      setC(await rpc<Cost>('analytics', 'delivery_cost', { p_days: 90 }));
      toast.success(value === null ? 'Default removed' : 'Default saved');
    } catch (err: any) { toast.error('That didn’t save', { detail: err.message }); }
    setSaving(false);
  }, []);

  if (!c || c.status === 'no_orders') return null;
  const cur = c.currency;
  const t = c.totals;
  const th = c.threshold;
  const onShop = (e: FormEvent) => { e.preventDefault(); save('', shopCost); };
  const onArea = (e: FormEvent) => { e.preventDefault(); if (!areaName.trim()) { toast.error('Type the area first'); return; } save(areaName, areaCost); };
  const guess = c.cost_basis !== 'actual';

  return (
    <section className="card stack" id="delivery-cost" aria-label="Delivery cost against delivery fee">
      <span><NewTag /><span className="muted">Delivery cost, last {c.days} days</span></span>
      <strong style={{ fontSize: 28, color: t.gap < 0 ? 'var(--danger, #b42318)' : undefined }}>
        {c.status === 'needs_cost' ? 'Cost not set' : `${t.gap < 0 ? 'Losing ' : 'Keeping '}${amount(Math.abs(t.gap), cur)}`}
      </strong>
      <p style={{ margin: 0 }}>{c.sentence}</p>
      {c.status === 'ok' && (
        <p className="muted" style={{ margin: 0 }}>
          Charged {amount(t.fee_charged, cur)} · cost {amount(t.delivery_cost, cur)}{t.cost_per_order != null ? ` (${amount(t.cost_per_order, cur)} a delivery)` : ''}
          {guess ? ' · Part of this uses your default or an average, not real courier fees' : ''}
          {t.orders_other_currency > 0 ? ` · ${t.orders_other_currency} orders in another currency left out` : ''}
          {t.orders_unknown > 0 ? ` · ${t.orders_unknown} orders with no cost known left out` : ''}
        </p>
      )}

      {c.areas.length > 0 && (
        <div className="table-wrap">
          <table aria-label="Delivery cost by area">
            <thead><tr><th>Area</th><th>Orders</th><th>Charged</th><th>Cost</th><th>Gap</th><th>Result</th></tr></thead>
            <tbody>
              {c.areas.map((a) => (
                <tr key={a.akey}>
                  <td>{a.area}</td>
                  <td>{a.orders}</td>
                  <td>{amount(a.fee_charged, cur)}</td>
                  <td>{amount(a.delivery_cost, cur)}{a.real_cost_orders < a.orders ? ' *' : ''}</td>
                  <td style={{ color: a.gap < 0 ? 'var(--danger, #b42318)' : undefined }}>{amount(a.gap, cur)}</td>
                  <td>{VERDICT[a.verdict]}{a.verdict === 'loses' && a.suggested_fee != null ? `, a fee of ${amount(a.suggested_fee, cur)} would cover it` : ''}</td>
                </tr>
              ))}
            </tbody>
          </table>
          <p className="muted small" style={{ margin: 0 }}>
            * includes orders costed with your default or the average courier fee. Areas with fewer than {t.min_orders_for_verdict} orders get no verdict.
          </p>
        </div>
      )}

      {th.free_orders > 0 && (
        <p className="muted" style={{ margin: 0 }}>
          Free delivery: {th.free_orders} of {th.free_orders + th.paid_orders} orders went free{th.free_over ? ` (free over ${amount(th.free_over, cur)})` : ''}, costing you {amount(th.free_cost, cur)}
          {th.free_cost_pct_of_basket != null ? `, ${th.free_cost_pct_of_basket}% of what those baskets were worth` : ''}.
          {th.just_over_orders ? ` ${th.just_over_orders} orders landed within 15% above the limit.` : ''}
        </p>
      )}

      {canEdit && (
        <div className="stack">
          <form onSubmit={onShop} style={{ display: 'flex', gap: 8, alignItems: 'end', flexWrap: 'wrap' }}>
            <label className="field" style={{ margin: 0 }}>
              <span>What a delivery usually costs you, when no courier fee is recorded</span>
              <input type="number" min="0" step="0.01" inputMode="decimal" value={shopCost} placeholder={c.defaults.shop != null ? String(c.defaults.shop) : c.defaults.average_real_fee != null ? `Average now ${c.defaults.average_real_fee}` : 'For example 15'}
                onChange={(e) => setShopCost(e.target.value)} />
            </label>
            <button type="submit" disabled={saving}>Save</button>
            {c.defaults.shop != null && <button type="button" disabled={saving} onClick={() => { setShopCost(''); save('', ''); }}>Remove</button>}
          </form>
          <form onSubmit={onArea} style={{ display: 'flex', gap: 8, alignItems: 'end', flexWrap: 'wrap' }}>
            <label className="field" style={{ margin: 0 }}>
              <span>Different cost for one area</span>
              <input value={areaName} maxLength={80} placeholder="Area, for example Dubai" onChange={(e) => setAreaName(e.target.value)} />
            </label>
            <label className="field" style={{ margin: 0 }}>
              <span>Cost a delivery</span>
              <input type="number" min="0" step="0.01" inputMode="decimal" value={areaCost} placeholder="Empty removes it" onChange={(e) => setAreaCost(e.target.value)} />
            </label>
            <button type="submit" disabled={saving}>Save area</button>
          </form>
          {c.defaults.areas.length > 0 && (
            <p className="muted small" style={{ margin: 0 }}>Area defaults: {c.defaults.areas.map((d) => `${d.area} ${amount(d.cost, cur)}`).join(', ')}</p>
          )}
        </div>
      )}
    </section>
  );
}
