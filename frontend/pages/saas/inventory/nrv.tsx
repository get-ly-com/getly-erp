import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import InventoryNav from '@/components/InventoryNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function NrvReview() {
  return <AppShell><Nrv /></AppShell>;
}

type Item = { id: string; sku: string | null; name: string; quantity: number; unit: string; avg_cost: number;
  stock_value: number; price: number | null; nrv_estimate: number; shortfall: number; reversible: number; original_cost: number | null };
type Writedown = { id: string; item: string; review_date: string; quantity: number; cost_before: number; nrv_per_unit: number; amount: number; reason: string };
type Reversal = { id: string; item: string; review_date: string; quantity: number; value_before: number; nrv_per_unit: number;
  cost_per_unit: number; amount: number; reason: string };

function Nrv() {
  const [pct, setPct] = useState('10');
  const [data, setData] = useState<{ items: Item[]; history: Writedown[]; reversals: Reversal[] } | null>(null);
  const [nrv, setNrv] = useState<Record<string, string>>({});
  const [reason, setReason] = useState('');
  const [error, setError] = useState('');
  const [all, setAll] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setData(await rpc('inventory', 'nrv_review', { p_cost_to_sell_pct: Number(pct || 0) }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [pct]);

  useEffect(() => { load(); }, [load]);

  const writeDown = (item: Item) => {
    const value = Number(nrv[item.id] ?? item.nrv_estimate);
    if (!reason.trim()) { setError('Add a reason before writing stock down'); return; }
    return run(async () => {
      try {
        const result = await rpc<any>('inventory', 'write_down_to_nrv', { p_item: item.id, p_nrv_per_unit: value, p_date: today(), p_reason: reason });
        if (result.amount > 0) toast.success(`${item.name} written down`, { detail: `${money(result.amount)} charged to Inventory Write-downs` });
        else toast.success(result.message);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const reverse = (item: Item) => {
    const value = Number(nrv[item.id] ?? item.nrv_estimate);
    if (!reason.trim()) { setError('Add a reason before reversing a write-down'); return; }
    return run(async () => {
      try {
        const result = await rpc<any>('inventory', 'reverse_nrv_writedown', { p_item: item.id, p_nrv_per_unit: value, p_date: today(), p_reason: reason });
        if (result.amount > 0) toast.success(`${item.name} write-down reversed`, { detail: `${money(result.amount)} credited to Inventory Write-downs` });
        else toast.success(result.message);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  if (!data) {
    return <div className="stack"><InventoryNav />{error ? <ErrorNotice message={error} onRetry={() => load()} /> : <SkeletonTable rows={6} columns={6} />}</div>;
  }

  const below = data.items.filter((i) => i.shortfall > 0);
  const shown = all ? data.items : data.items.filter((i) => i.shortfall > 0 || Number(i.reversible) > 0);
  const total = below.reduce((s, i) => s + Number(i.shortfall), 0);

  return (
    <div className="stack">
      <InventoryNav />
      <div className="page-head">
        <div>
          <h1>Net realisable value</h1>
          <p className="muted">IAS 2: stock is carried at the lower of cost and net realisable value (what it will sell for, less the costs to sell it).</p>
        </div>
      </div>

      <ErrorNotice message={error} />
      <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'item' : 'items'} shown</p>

      <div className="card">
        <div className="report-filters">
          <label>Costs to sell (% of price)<input type="number" min="0" max="100" step="1" value={pct} onChange={(e) => setPct(e.target.value)} /></label>
          <label>Reason for write-downs<input maxLength={500} placeholder="e.g. Old packaging, selling at clearance prices" value={reason} onChange={(e) => setReason(e.target.value)} /></label>
          <label className="check"><input type="checkbox" checked={all} onChange={(e) => setAll(e.target.checked)} /> Show all items</label>
        </div>
        <p>{below.length ? <><strong>{below.length}</strong> items worth less than cost, shortfall <strong>{money(total)}</strong></> : 'No items are below cost at their selling price.'}</p>
      </div>

      <div className="card table-wrap">
        {shown.length === 0 ? (
          <EmptyState compact icon="inventory" title="Nothing to write down" line="Tick Show all items to set a value for any item by hand, for example damaged or obsolete stock." />
        ) : (
          <table>
            <thead><tr><th>Item</th><th className="num">On hand</th><th className="num">Cost / unit</th><th className="num">Price</th><th className="num">NRV / unit</th><th className="num">Shortfall</th><th /></tr></thead>
            <tbody>
              {shown.map((i) => {
                const value = nrv[i.id] ?? String(i.nrv_estimate);
                const gap = Math.max(Number(i.stock_value) - Number(value || 0) * i.quantity, 0);
                const back = Number(i.reversible) > 0 && i.original_cost !== null
                  ? Math.min(Math.max(Math.min(Number(value || 0), Number(i.original_cost)) * i.quantity - Number(i.stock_value), 0), Number(i.reversible)) : 0;
                return (
                  <tr key={i.id}>
                    <td>{i.name} {i.sku && <span className="muted">{i.sku}</span>}</td>
                    <td className="num">{i.quantity} {i.unit}</td>
                    <td className="num">{money(i.avg_cost)}</td>
                    <td className="num">{i.price === null ? '—' : money(i.price)}</td>
                    <td className="num"><input aria-label={`NRV per unit for ${i.name}`} type="number" min="0" step="any" style={{ width: 96 }} value={value} onChange={(e) => setNrv({ ...nrv, [i.id]: e.target.value })} /></td>
                    <td className="num">{money(gap)}</td>
                    <td className="num">
                      {back > 0
                        ? <button type="button" className="ghost small" disabled={busy} title={`Up to ${money(i.reversible)}, capped at original cost ${money(i.original_cost ?? 0)} a unit`} onClick={() => reverse(i)}>Reverse {money(back)}</button>
                        : <button type="button" className="primary small" disabled={busy || gap <= 0} onClick={() => writeDown(i)}>Write down</button>}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        )}
      </div>

      {data.history.length > 0 && (
        <div className="card table-wrap">
          <h2>Write-downs</h2>
          <table>
            <thead><tr><th>Date</th><th>Item</th><th className="num">Qty</th><th className="num">Cost before</th><th className="num">NRV / unit</th><th className="num">Write-down</th><th>Reason</th></tr></thead>
            <tbody>
              {data.history.map((w) => (
                <tr key={w.id}>
                  <td>{formatDate(w.review_date)}</td><td>{w.item}</td><td className="num">{w.quantity}</td>
                  <td className="num">{money(w.cost_before)}</td><td className="num">{money(w.nrv_per_unit)}</td>
                  <td className="num">{money(w.amount)}</td><td className="muted">{w.reason}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {(data.reversals || []).length > 0 && (
        <div className="card table-wrap">
          <h2>Reversals</h2>
          <p className="muted">When net realisable value recovers, earlier write-downs are reversed, never above original cost.</p>
          <table>
            <thead><tr><th>Date</th><th>Item</th><th className="num">Qty</th><th className="num">Value before</th><th className="num">NRV / unit</th><th className="num">Cost cap / unit</th><th className="num">Reversed</th><th>Reason</th></tr></thead>
            <tbody>
              {data.reversals.map((r) => (
                <tr key={r.id}>
                  <td>{formatDate(r.review_date)}</td><td>{r.item}</td><td className="num">{r.quantity}</td>
                  <td className="num">{money(r.value_before)}</td><td className="num">{money(r.nrv_per_unit)}</td>
                  <td className="num">{money(r.cost_per_unit)}</td><td className="num">{money(r.amount)}</td><td className="muted">{r.reason}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
