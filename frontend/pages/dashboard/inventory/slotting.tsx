import { useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav from '@/components/InventoryNav';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

// "Shelf placement": put fast movers in the pick slots nearest dispatch that can hold them.
// POST /api/inventory/warehouse/slotting/plan (nothing is saved)

type Sku = { sku: string; velocity: string; size: string };
type Slot = { id: string; capacity: string; distance: string };
type Item = { id: string; name: string; sku?: string };

const REASONS: Record<string, string> = {
  too_large: 'Too big for every slot',
  no_free_slot: 'Every slot that fits is taken by a faster mover'
};

export default function Slotting() {
  return <AppShell><SlottingApp /></AppShell>;
}

function SlottingApp() {
  const [items, setItems] = useState<Item[]>([]);
  const [skus, setSkus] = useState<Sku[]>([{ sku: '', velocity: '', size: '' }]);
  const [slots, setSlots] = useState<Slot[]>([{ id: '', capacity: '', distance: '' }]);
  const [plan, setPlan] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    api.get('/api/inventory/items').then((rows) => setItems(Array.isArray(rows) ? rows : rows?.items || [])).catch(() => setItems([]));
  }, []);

  const setSku = (i: number, patch: Partial<Sku>) => { setSkus(skus.map((row, j) => (j === i ? { ...row, ...patch } : row))); setPlan(null); };
  const setSlot = (i: number, patch: Partial<Slot>) => { setSlots(slots.map((row, j) => (j === i ? { ...row, ...patch } : row))); setPlan(null); };
  const nameOf = (code: string) => items.find((item) => item.sku === code)?.name;

  const planIt = () => run(async () => {
    try {
      setPlan(await api.post('/api/inventory/warehouse/slotting/plan', {
        skus: skus.filter((row) => row.sku.trim()).map((row) => ({ sku: row.sku.trim(), velocity: Number(row.velocity || 0), size: Number(row.size) })),
        slots: slots.filter((row) => row.id.trim()).map((row) => ({ id: row.id.trim(), capacity: Number(row.capacity), distance: Number(row.distance || 0) }))
      }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <div className="stack">
      <PageHead title="Shelf placement" line="Put your fastest sellers in the pick slots closest to dispatch, so pickers walk less." />
      <InventoryNav />
      {error && <ErrorNotice message={error} />}
      <datalist id="slotting-skus">
        {items.filter((item) => item.sku).map((item) => <option key={item.id} value={item.sku}>{item.name}</option>)}
      </datalist>

      <div className="card stack">
        <h2>Items</h2>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Item code</th><th>Picks per day</th><th>Size</th><th /></tr></thead>
            <tbody>
              {skus.map((row, i) => (
                <tr key={i}>
                  <td><input aria-label="Item code" list="slotting-skus" value={row.sku} onChange={(e) => setSku(i, { sku: e.target.value })} /></td>
                  <td><input aria-label="Picks per day" type="number" min="0" step="any" value={row.velocity} onChange={(e) => setSku(i, { velocity: e.target.value })} style={{ width: 90 }} /></td>
                  <td><input aria-label="Size" type="number" min="0" step="any" value={row.size} onChange={(e) => setSku(i, { size: e.target.value })} style={{ width: 90 }} /></td>
                  <td><button type="button" className="small ghost" disabled={skus.length === 1} onClick={() => { setSkus(skus.filter((_, j) => j !== i)); setPlan(null); }}>Remove</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <div><button type="button" className="small" onClick={() => setSkus([...skus, { sku: '', velocity: '', size: '' }])}>Add an item</button></div>

        <h2>Pick slots</h2>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Slot</th><th>Holds up to (same unit as size)</th><th>Distance to dispatch</th><th /></tr></thead>
            <tbody>
              {slots.map((row, i) => (
                <tr key={i}>
                  <td><input aria-label="Slot" value={row.id} placeholder="A-01-1" onChange={(e) => setSlot(i, { id: e.target.value })} /></td>
                  <td><input aria-label="Capacity" type="number" min="0" step="any" value={row.capacity} onChange={(e) => setSlot(i, { capacity: e.target.value })} style={{ width: 90 }} /></td>
                  <td><input aria-label="Distance" type="number" min="0" step="any" value={row.distance} onChange={(e) => setSlot(i, { distance: e.target.value })} style={{ width: 90 }} /></td>
                  <td><button type="button" className="small ghost" disabled={slots.length === 1} onClick={() => { setSlots(slots.filter((_, j) => j !== i)); setPlan(null); }}>Remove</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <div><button type="button" className="small" onClick={() => setSlots([...slots, { id: '', capacity: '', distance: '' }])}>Add a slot</button></div>
        <div className="form-actions">
          <button type="button" className="primary" disabled={busy || !skus.some((r) => r.sku.trim()) || !slots.some((r) => r.id.trim())} onClick={planIt}>Plan placement</button>
        </div>
      </div>

      {plan && (
        <div className="card stack" aria-live="polite">
          <h2>Where each item goes</h2>
          {plan.assignments.length === 0 ? (
            <EmptyState compact icon="inbox" title="Nothing could be placed" line="Add bigger slots, or check the item sizes." />
          ) : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Item</th><th>Slot</th><th>Picks per day</th><th>Distance</th></tr></thead>
                <tbody>
                  {plan.assignments.map((row: any) => (
                    <tr key={row.sku}><td>{row.sku}{nameOf(row.sku) ? <span className="muted small"> {nameOf(row.sku)}</span> : null}</td><td>{row.slot_id}</td><td>{row.velocity}</td><td>{row.distance}</td></tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          {plan.unplaced.length > 0 && (
            <>
              <h3>Not placed</h3>
              <ul>{plan.unplaced.map((row: any) => <li key={row.sku}>{row.sku}: {REASONS[row.reason] || row.reason}</li>)}</ul>
            </>
          )}
          <p className="muted small">This plan is not saved.</p>
        </div>
      )}
    </div>
  );
}
