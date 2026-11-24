import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import InventoryNav, { Attention, SearchBox, StockBar } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, money } from '@/lib/api';
import styles from '@/styles/inventory.module.css';

export default function Reorder() {
  return <AppShell><ReorderApp /></AppShell>;
}

function ReorderApp() {
  const router = useRouter();
  const [rows, setRows] = useState<any[] | null>(null);
  const [suppliers, setSuppliers] = useState<any[]>([]);
  const [expected, setExpected] = useState('');
  const [made, setMade] = useState<any[]>([]);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [search, setSearch] = useState('');
  const [show, setShow] = useState<'all' | 'out' | 'nosupplier' | 'chosen'>('all');

  const load = async () => {
    try {
      const [suggestions, supplierRows] = await Promise.all([
        api.get('/api/inventory/reorder'),
        api.get('/api/inventory/suppliers').catch(() => [])
      ]);
      setRows(suggestions.map((row: any) => ({
        ...row,
        chosen: Boolean(row.vendor_id),
        quantity: String(row.suggested),
        unit_price: Number(row.unit_cost) ? String(Number(row.unit_cost)) : '',
        vendor_id: row.vendor_id || ''
      })));
      setSuppliers(supplierRows);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const set = (itemId: string, field: string, value: any) =>
    setRows((rows || []).map((row) => (row.item_id === itemId ? { ...row, [field]: value } : row)));

  const chosen = (rows || []).filter((row) => row.chosen);
  const total = chosen.reduce((sum, row) => sum + Number(row.quantity || 0) * Number(row.unit_price || 0), 0);
  const supplierCount = new Set(chosen.map((row) => row.vendor_id)).size;
  const all = rows || [];
  const outRows = all.filter((row) => Number(row.on_hand) <= 0);
  const noSupplier = all.filter((row) => !row.vendor_id);
  const q = search.trim().toLowerCase();
  const visible = all.filter((row) => (show === 'all' || (show === 'out' ? Number(row.on_hand) <= 0 : show === 'chosen' ? row.chosen : !row.vendor_id))
    && (!q || `${row.name} ${row.sku}`.toLowerCase().includes(q)));
  const filtered = Boolean(q) || show !== 'all';

  const create = async () => {
    setBusy(true);
    try {
      const result = await api.post('/api/inventory/reorder', {
        expected_date: expected || null,
        lines: chosen.map((row) => ({ item_id: row.item_id, quantity: row.quantity, unit_price: row.unit_price || 0, vendor_id: row.vendor_id }))
      });
      setMade(result);
      await load();
      toast.success(`${result.length} purchase ${result.length === 1 ? 'order' : 'orders'} drafted`, {
        detail: result.map((order: any) => `${order.po_number} for ${order.vendor}`).join(', '),
        action: { label: 'Open', onClick: () => router.push('/dashboard/accounting/purchase-orders') }
      });
    } catch (err: any) {
      toast.error('Could not draft the orders', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className={`stack ${styles.screen}`}>
      <div className="page-head">
        <div>
          <h1>Reorder</h1>
          <p className="muted">What is running low, and one click to draft the orders.</p>
        </div>
      </div>
      <InventoryNav />

      {!rows ? <SkeletonStats count={4} /> : rows.length > 0 && (
        <>
          <Attention tone={outRows.length ? 'bad' : 'warn'} points={[
            outRows.length > 0 && { label: `${outRows.length} already out of stock`, action: 'Show', onClick: () => setShow('out') },
            noSupplier.length > 0 && { label: `${noSupplier.length} without a supplier, so they cannot be ordered yet`, action: 'Show', onClick: () => setShow('nosupplier') }
          ]} />
          <div className={styles.statRow}>
            <Stat label="Items to reorder" value={rows.length} tone="warn" note={`${outRows.length} out of stock`} />
            <Stat label="Order total" value={money(total)} note="before tax" />
            <Stat label="Chosen" value={chosen.length} note={`${supplierCount} ${supplierCount === 1 ? 'supplier' : 'suppliers'}`} />
          </div>
          <div className={styles.toolbar}>
            <SearchBox value={search} onChange={setSearch} label="Search items" placeholder="Name or SKU" />
            <Segmented label="Show" value={show} onChange={setShow} options={[
              { value: 'all', label: `All ${all.length}` },
              { value: 'out', label: `Out ${outRows.length}` },
              { value: 'nosupplier', label: `No supplier ${noSupplier.length}` },
              { value: 'chosen', label: `Chosen ${chosen.length}` }
            ]} />
          </div>
        </>
      )}

      <p className="muted small">
        Items at or below their reorder level, counting what's already on purchase orders and draft bills. Choose what to buy and
        draft purchase orders are made, one per supplier, in Accounting. When an order is approved and billed, the stock comes in
        at what you paid.
      </p>
      <ErrorNotice message={error} onRetry={() => load()} />
      {made.length > 0 && (
        <p className="notice" role="status">
          Made {made.map((order) => `${order.po_number} for ${order.vendor}`).join(', ')}.{' '}
          <Link href="/dashboard/accounting/purchase-orders">Open purchase orders</Link> to submit {made.length === 1 ? 'it' : 'them'} for approval.
        </p>
      )}

      {!rows ? <SkeletonTable rows={5} columns={6} /> : rows.length === 0 ? (
        <div className="card">
          <EmptyState tone="done" icon="inventory" title="Nothing needs reordering" line="Every item is above its reorder level. Set a reorder level on items to see suggestions here."
            action={{ label: 'See items', href: '/dashboard/inventory' }} />
        </div>
      ) : visible.length === 0 ? (
        <div className="card">
          <EmptyState compact icon="search" title="No items match" line="Try another name or filter."
            action={filtered ? { label: 'Clear filters', onClick: () => { setSearch(''); setShow('all'); } } : undefined} />
        </div>
      ) : (
      <div className="card table-wrap">
          <table>
            <thead>
              <tr>
                <th><span className="sr-only">Choose</span></th><th>Item</th><th className="num">On hand</th><th className={`num ${styles.hideSm}`}>On order</th>
                <th className={styles.hideMd}>Stock</th><th className="num">Order</th><th className={`num ${styles.hideSm}`}>Cost each</th><th>Supplier</th><th className={`num ${styles.hideSm}`}>Line total</th>
              </tr>
            </thead>
            <tbody>
              {visible.map((row) => (
                <tr key={row.item_id} className={row.chosen ? styles.chosenRow : ''}>
                  <td><input type="checkbox" aria-label={`Order ${row.name}`} checked={row.chosen} onChange={(e) => set(row.item_id, 'chosen', e.target.checked)} style={{ width: 22, height: 22 }} /></td>
                  <td className="wrap"><div className={styles.itemName}>{row.name}</div><span className={styles.sku}>{row.sku}</span></td>
                  <td className="num">{row.on_hand} <span className="muted">{row.unit}</span>{Number(row.on_hand) <= 0 && <> <span className="badge out">Out</span></>}{!row.vendor_id && <div className="muted small">No supplier</div>}</td>
                  <td className={`num ${styles.hideSm}`}>{Number(row.on_order) || <span className="muted">0</span>}</td>
                  <td className={styles.hideMd}>
                    <StockBar item={{ quantity: row.on_hand, reorder_level: row.reorder_level, reorder_to: row.reorder_to, unit: row.unit }} bare />
                    <div className="muted small" style={{ marginTop: 4 }}>Reorder at {row.reorder_level}{row.reorder_to > row.reorder_level ? `, up to ${row.reorder_to}` : ''}</div>
                  </td>
                  <td className="num">
                    <input aria-label={`Quantity of ${row.name}`} type="number" min="1" step="1" style={{ width: 80 }}
                      value={row.quantity} onChange={(e) => set(row.item_id, 'quantity', e.target.value)} />
                  </td>
                  <td className={`num ${styles.hideSm}`}>
                    <input aria-label={`Cost of ${row.name}`} type="number" min="0" step="0.0001" style={{ width: 100 }}
                      value={row.unit_price} onChange={(e) => set(row.item_id, 'unit_price', e.target.value)} />
                  </td>
                  <td>
                    <select aria-label={`Supplier for ${row.name}`} value={row.vendor_id} onChange={(e) => set(row.item_id, 'vendor_id', e.target.value)}>
                      <option value="">Choose…</option>
                      {suppliers.map((supplier) => <option key={supplier.id} value={supplier.id}>{supplier.name}</option>)}
                    </select>
                  </td>
                  <td className={`num ${styles.hideSm}`}>{money(Number(row.quantity || 0) * Number(row.unit_price || 0))}</td>
                </tr>
              ))}
            </tbody>
          </table>
      </div>
      )}

      {rows && rows.length > 0 && (
        <div className={styles.orderBar}>
          <div className={styles.orderTotal}>
            <span className="stat-label">{chosen.length} chosen</span>
            <strong>{money(total)}</strong>
          </div>
          <label>Expected by<input type="date" value={expected} onChange={(e) => setExpected(e.target.value)} /></label>
          <div className="form-actions" style={{ margin: 0 }}>
            <button type="button" className="primary" onClick={create} aria-busy={busy || undefined} disabled={busy || chosen.length === 0 || chosen.some((row) => !row.vendor_id)}>
              {busy ? 'Drafting orders…' : chosen.length === 0 ? 'Choose items to order'
                : `Draft ${supplierCount} purchase ${supplierCount === 1 ? 'order' : 'orders'} (${money(total)} before tax)`}
            </button>
          </div>
          {chosen.some((row) => !row.vendor_id) && <p className="muted small" style={{ flexBasis: '100%', margin: 0 }}>Choose a supplier for every ticked item. You can set a usual supplier on each item.</p>}
          {suppliers.length === 0 && <p className="muted small" style={{ flexBasis: '100%', margin: 0 }}>Add suppliers under Vendors in Accounting first.</p>}
        </div>
      )}
    </div>
  );
}
