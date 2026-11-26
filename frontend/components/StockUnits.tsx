import { FormEvent, useCallback, useEffect, useState } from 'react';
import Link from 'next/link';
import { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import Segmented from '@/components/ui/Segmented';
import { toast } from '@/components/Toast';
import { api, formatDate } from '@/lib/api';
import { count } from '@/lib/format';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/inventory.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Units of measure and committed stock (migration 893). Stock always moves in the item's base unit;
// alternate units ("case of 12") only change how an order line is typed in.

export type Unit = { id?: string; name: string; factor: number; buy_default?: boolean; sell_default?: boolean };
export type ItemUnits = { item_id: string; base: string; units: Unit[] };
type Availability = { item_id: string; on_hand: number; committed: number; available: number; orders: number };

const plural = (n: number, word: string) => `${count(n)} ${word}`;

// Committed and available for every item that has open orders, keyed by item id
export function useCommitted(reloadKey: unknown) {
  const [rows, setRows] = useState<Record<string, Availability>>({});
  useEffect(() => {
    rpc<{ items: Availability[] }>('inventory', 'stock_availability')
      .then((data) => setRows(Object.fromEntries((data?.items || []).map((row) => [row.item_id, row]))))
      .catch(() => setRows({}));
  }, [reloadKey]);
  return rows;
}

// One line under the stock bar on the list: only shows when some of the stock is promised
export function CommittedNote({ row }: { row?: Availability }) {
  if (!row || !Number(row.committed)) return null;
  const short = Number(row.available) < 0;
  return (
    <div className={`small ${short ? 'error' : 'muted'}`}>
      {count(Number(row.committed))} committed, {short ? `${count(-Number(row.available))} short` : `${count(Number(row.available))} available`}
    </div>
  );
}

// Every item's alternate units, for unit pickers on order lines
export function useItemUnits(enabled = true) {
  const [map, setMap] = useState<Record<string, ItemUnits>>({});
  useEffect(() => {
    if (!enabled) return;
    rpc<ItemUnits[]>('inventory', 'units_for_items', { p_items: null })
      .then((rows) => setMap(Object.fromEntries((rows || []).map((row) => [row.item_id, row]))))
      .catch(() => setMap({}));
  }, [enabled]);
  return map;
}

// A saved order line holds base units plus what was typed (uom, uom_quantity, uom_price).
// Put it back the way it was typed so the form shows cases again; the server converts on save.
export function toEntryLine(line: any) {
  if (!line?.uom || line.uom_quantity === undefined) return line;
  const { uom_quantity, uom_price, uom_factor, ...rest } = line;
  return { ...rest, quantity: String(uom_quantity), unit_price: String(uom_price ?? '') };
}

// Unit picker: the base unit plus the item's alternate units. Renders nothing for items with one unit.
export function UnitSelect({ units, value, onChange, label = 'Unit', extra }: {
  units?: ItemUnits; value: string; onChange: (unit: string) => void; label?: string; extra?: Unit;
}) {
  const options: Unit[] = [...(units?.units || [])];
  if (extra?.name && !options.some((unit) => unit.name.toLowerCase() === extra.name.toLowerCase())) options.push(extra);
  if (!units && !extra) return null;
  if (options.length === 0) return null;
  const base = units?.base || '';
  return (
    <select aria-label={label} value={value} onChange={(e) => onChange(e.target.value)}>
      <option value="">{base || 'Base unit'}</option>
      {options.map((unit) => (
        <option key={unit.name} value={unit.name}>{unit.name} of {Number(unit.factor)}{base ? ` ${base}` : ''}</option>
      ))}
    </select>
  );
}

// Stock items for order line pickers (id, name, sku, unit)
export function useStockItems() {
  const [items, setItems] = useState<any[]>([]);
  useEffect(() => { api.get('/api/inventory/items').then((rows) => setItems(rows || [])).catch(() => setItems([])); }, []);
  return items;
}

// Under a purchase order line: pick the stock item and the unit it is bought in.
// A stock line always books to 1400 Inventory, and stock arrives in the item's base unit.
export function StockLinePicker({ line, items, units, stockAccountId, onChange }: {
  line: any; items: any[]; units: Record<string, ItemUnits>; stockAccountId?: string; onChange: (changes: any) => void;
}) {
  if (items.length === 0 && !line.item_id) return null;
  const item = items.find((row) => row.id === line.item_id);
  const itemUnits = line.item_id ? units[line.item_id] : undefined;
  const factor = unitFactor(itemUnits, line.uom || '');
  const pick = (id: string) => {
    const chosen = items.find((row) => row.id === id);
    onChange(chosen
      ? { item_id: id, description: line.description || chosen.name, account_id: stockAccountId || line.account_id, uom: defaultUnit(units[id], 'buy') }
      : { item_id: '', uom: '' });
  };
  return (
    <div className="row-actions" style={{ flexWrap: 'wrap', margin: '2px 0 8px' }}>
      <select aria-label="Stock item" value={line.item_id || ''} onChange={(e) => pick(e.target.value)}>
        <option value="">Not a stock item</option>
        {items.map((row) => <option key={row.id} value={row.id}>{row.name}{row.sku ? ` (${row.sku})` : ''}</option>)}
      </select>
      {line.item_id && itemUnits && (
        <UnitSelect label="Bought in" units={itemUnits} value={line.uom || ''} onChange={(uom) => onChange({ uom })} />
      )}
      {line.item_id && factor > 1 && Number(line.quantity) > 0 && (
        <span className="muted small">{count(Number(line.quantity))} {line.uom} = {count(Number(line.quantity) * factor)} {item?.unit || itemUnits?.base}, price is per {line.uom}</span>
      )}
    </div>
  );
}

// The default unit to buy (or sell) an item in, or '' for the base unit
export const defaultUnit = (units: ItemUnits | undefined, kind: 'buy' | 'sell') =>
  units?.units.find((unit) => (kind === 'buy' ? unit.buy_default : unit.sell_default))?.name || '';

export const unitFactor = (units: ItemUnits | undefined, name: string, fallback?: Unit) => {
  if (!name) return 1;
  const found = units?.units.find((unit) => unit.name.toLowerCase() === name.toLowerCase())
    || (fallback && fallback.name.toLowerCase() === name.toLowerCase() ? fallback : undefined);
  return found ? Number(found.factor) : 1;
};

// Item drawer: on hand, committed and available, which orders hold the stock, and the short order setting
export function AvailabilityPanel({ item, reloadKey }: { item: any; reloadKey?: unknown }) {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const account = useAccount();
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setData(await rpc('inventory', 'item_availability', { p_item: item.id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [item.id]);
  useEffect(() => { load(); }, [load, reloadKey]);

  const setMode = (mode: string) => run(async () => {
    try {
      await rpc('inventory', 'save_stock_settings', { p_data: { short_orders: mode } });
      await load();
      toast.success(mode === 'block' ? 'Short orders are blocked' : 'Short orders get a warning');
    } catch (err: any) {
      toast.error('Could not save', { detail: err.message });
    }
  });

  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!data) return null;
  const short = Number(data.available) < 0;
  return (
    <div style={{ marginBottom: 20 }}>
      <div className={styles.drawerTop} style={{ marginBottom: 8 }}>
        <div className={styles.tile}><span className="stat-label">On hand</span><strong>{count(Number(data.on_hand))}</strong></div>
        <div className={styles.tile}><span className="stat-label">Committed</span><strong>{count(Number(data.committed))}</strong></div>
        <div className={styles.tile}><span className="stat-label">Available</span><strong className={short ? 'error' : undefined}>{count(Number(data.available))}</strong></div>
      </div>
      <p className="muted small" style={{ margin: 0 }}>
        {Number(data.committed) > 0
          ? `${plural(Number(data.committed), data.unit)} promised to open orders. It leaves stock when delivered and comes back if the order is cancelled.`
          : 'Nothing is promised to open orders.'}
      </p>
      {data.orders.length > 0 && (
        <ul className="small" style={{ margin: '8px 0 0', paddingLeft: 18 }}>
          {data.orders.map((row: any) => (
            <li key={row.source + row.order_id}>
              {row.source === 'sales_order' ? <Link href="/dashboard/revenue/orders">{row.ref}</Link> : <Link href="/dashboard/shop/orders">Shop order {row.ref}</Link>}
              {row.party ? ` for ${row.party}` : ''}: {count(Number(row.quantity))} {data.unit}, {formatDate(row.order_date)}
            </li>
          ))}
        </ul>
      )}
      {account?.isManager && (
        <div className="row-actions" style={{ marginTop: 12, flexWrap: 'wrap' }}>
          <span className="muted small">When a new order is short</span>
          <Segmented label="When a new order is short" size="sm" value={data.short_orders} onChange={(mode) => { if (!busy) setMode(mode); }} options={[
            { value: 'warn', label: 'Warn' }, { value: 'block', label: 'Block' }
          ]} />
        </div>
      )}
    </div>
  );
}

// Item drawer: alternate units with how many base units each holds
export function UnitsPanel({ item, onChanged }: { item: any; onChanged?: () => void }) {
  const [data, setData] = useState<ItemUnits | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<any>(null);
  const account = useAccount();
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setData(await rpc('inventory', 'item_units', { p_item: item.id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [item.id]);
  useEffect(() => { load(); }, [load]);

  const remove = (unit: Unit) => run(async () => {
    if (!(await confirmDialog(`Remove the ${unit.name} unit? Orders already placed in ${unit.name} keep their quantities.`))) return;
    try {
      await rpc('inventory', 'delete_item_unit', { p_id: unit.id });
      await load();
      onChanged?.();
      toast.success('Unit removed', { detail: unit.name });
    } catch (err: any) {
      toast.error('Could not remove', { detail: err.message });
    }
  });

  return (
    <>
      <h3 className={styles.section}>Units</h3>
      <ErrorNotice message={error} onRetry={load} />
      {data && (
        <>
          <p className="muted small" style={{ marginTop: 0 }}>
            Stock is counted in {data.base}. Add a unit like a case or a box to buy or sell in it; stock still moves in {data.base}.
          </p>
          {data.units.length > 0 && (
            <ul className={styles.moves}>
              {data.units.map((unit) => (
                <li key={unit.id} className={styles.move}>
                  <span className={styles.moveText}>
                    <span>1 {unit.name} = {Number(unit.factor)} {data.base}</span>
                    <span className="muted small">{[unit.buy_default && 'Buy in this', unit.sell_default && 'Sell in this'].filter(Boolean).join(', ') || 'Either way'}</span>
                  </span>
                  {account?.canEdit !== false && (
                    <span className="row-actions">
                      <button type="button" className="small" onClick={() => setForm({ ...unit, factor: String(unit.factor) })}>Edit</button>
                      <button type="button" className="small danger" disabled={busy} onClick={() => remove(unit)}>Remove</button>
                    </span>
                  )}
                </li>
              ))}
            </ul>
          )}
          {account?.canEdit !== false && (
            <button type="button" className="small" onClick={() => setForm({ name: '', factor: '', buy_default: data.units.length === 0, sell_default: false })}>Add unit</button>
          )}
        </>
      )}
      {form && data && (
        <UnitForm item={item} base={data.base} initial={form} onClose={() => setForm(null)}
          onSaved={async () => { setForm(null); await load(); onChanged?.(); }} />
      )}
    </>
  );
}

function UnitForm({ item, base, initial, onClose, onSaved }: { item: any; base: string; initial: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState<any>(initial);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (field: string, value: unknown) => setForm({ ...form, [field]: value });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('inventory', 'save_item_unit', { p_data: { id: form.id || null, item_id: item.id, name: form.name, factor: form.factor,
          buy_default: !!form.buy_default, sell_default: !!form.sell_default } });
        toast.success(form.id ? 'Unit saved' : 'Unit added', { detail: `1 ${form.name} = ${form.factor} ${base}` });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={form.id ? `Edit ${initial.name}` : `New unit for ${item.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Unit name<input required maxLength={20} placeholder="case" value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>How many {base} in one<input required type="number" min="0.000001" step="any" placeholder="12" value={form.factor} onChange={(e) => set('factor', e.target.value)} /></label>
        </div>
        <label className="check"><input type="checkbox" checked={!!form.buy_default} onChange={(e) => set('buy_default', e.target.checked)} /> Buy in this unit by default</label>
        <label className="check"><input type="checkbox" checked={!!form.sell_default} onChange={(e) => set('sell_default', e.target.checked)} /> Sell in this unit by default</label>
        {form.id && <p className="muted small">Orders already placed keep the size they were placed with.</p>}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
