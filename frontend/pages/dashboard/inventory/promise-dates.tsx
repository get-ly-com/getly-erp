import { useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav from '@/components/InventoryNav';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

// "When can we deliver?" Available-to-promise for one item, and split shipments for a whole order.
// POST /api/inventory/atp/promise saves the promise; POST /api/inventory/atp/split only plans.

type Item = { id: string; name: string; sku?: string; quantity?: number; unit?: string };
type DatedRow = { date: string; quantity: string };
type Line = { item_id: string; quantity: string };

const STATUS: Record<string, string> = {
  promised: 'Yes, in full',
  partial: 'Only part of it',
  none: 'Not with the stock we know about'
};

const num = (value: string) => Number(value);

export default function PromiseDates() {
  return <AppShell><PromiseApp /></AppShell>;
}

function DatedRows({ label, dateLabel, rows, onChange }: {
  label: string; dateLabel: string; rows: DatedRow[]; onChange: (rows: DatedRow[]) => void;
}) {
  const set = (index: number, patch: Partial<DatedRow>) => onChange(rows.map((row, i) => (i === index ? { ...row, ...patch } : row)));
  return (
    <fieldset className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
      <legend className="small"><strong>{label}</strong></legend>
      {rows.length === 0 && <p className="muted small">None added.</p>}
      {rows.map((row, i) => (
        <div className="report-filters" key={i}>
          <label>{dateLabel}<input type="date" value={row.date} onChange={(e) => set(i, { date: e.target.value })} /></label>
          <label>Quantity<input type="number" min="0" step="any" value={row.quantity} onChange={(e) => set(i, { quantity: e.target.value })} /></label>
          <button type="button" className="small ghost" onClick={() => onChange(rows.filter((_, j) => j !== i))}>Remove</button>
        </div>
      ))}
      <div><button type="button" className="small" onClick={() => onChange([...rows, { date: today(), quantity: '' }])}>Add a row</button></div>
    </fieldset>
  );
}

function PromiseApp() {
  const [items, setItems] = useState<Item[]>([]);
  const [loaded, setLoaded] = useState(false);
  const [loadError, setLoadError] = useState('');
  const [error, setError] = useState('');

  const [itemId, setItemId] = useState('');
  const [quantity, setQuantity] = useState('');
  const [onHand, setOnHand] = useState('');
  const [receipts, setReceipts] = useState<DatedRow[]>([]);
  const [commitments, setCommitments] = useState<DatedRow[]>([]);
  const [promise, setPromise] = useState<any>(null);

  const [lines, setLines] = useState<Line[]>([{ item_id: '', quantity: '' }]);
  const [split, setSplit] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const rows = await api.get('/api/inventory/items');
      setItems(Array.isArray(rows) ? rows : rows?.items || []);
      setLoadError('');
    } catch (err: any) {
      setLoadError(err.message);
    } finally {
      setLoaded(true);
    }
  };

  useEffect(() => { load(); }, []);

  const itemName = (id: string) => {
    const item = items.find((row) => row.id === id);
    return item ? `${item.name}${item.sku ? ` (${item.sku})` : ''}` : id;
  };

  const chooseItem = (id: string) => {
    setItemId(id);
    const item = items.find((row) => row.id === id);
    setOnHand(item ? String(item.quantity ?? 0) : '');
    setPromise(null);
  };

  const check = () => run(async () => {
    try {
      const result = await api.post('/api/inventory/atp/promise', {
        item_id: itemId,
        quantity: num(quantity),
        on_hand: num(onHand || '0'),
        receipts: receipts.map((row) => ({ date: row.date, quantity: num(row.quantity || '0') })),
        commitments: commitments.map((row) => ({ due_date: row.date, quantity: num(row.quantity || '0') }))
      });
      setPromise(result);
      setError('');
      toast.success('Answer saved', { detail: result.promised_date ? `Promise date ${formatDate(result.promised_date)}` : 'Nothing can be promised yet.' });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const planSplit = () => run(async () => {
    try {
      const chosen = lines.filter((line) => line.item_id && num(line.quantity) > 0);
      const stock: Record<string, number> = {};
      chosen.forEach((line) => { stock[line.item_id] = Number(items.find((row) => row.id === line.item_id)?.quantity ?? 0); });
      const result = await api.post('/api/inventory/atp/split', {
        on_hand: stock,
        lines: chosen.map((line, i) => ({ line_id: `Line ${i + 1}`, item_id: line.item_id, quantity: num(line.quantity) }))
      });
      setSplit(result);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  });

  const setLine = (index: number, patch: Partial<Line>) => { setLines(lines.map((line, i) => (i === index ? { ...line, ...patch } : line))); setSplit(null); };
  const itemOptions = items.map((item) => <option key={item.id} value={item.id}>{item.name}{item.sku ? ` (${item.sku})` : ''}</option>);

  return (
    <div className="stack">
      <PageHead title="When can we deliver?" line="Check the date you can promise a customer, based on stock on hand, goods coming in and orders already promised." />
      <InventoryNav />
      {loadError && <ErrorNotice title="Could not load your items" message={loadError} onRetry={load} />}
      {error && <ErrorNotice message={error} />}

      {!loaded ? (
        <div className="card" style={{ display: 'grid', gap: 10 }}>
          <Skeleton width={200} height={18} /><Skeleton width="60%" height={13} /><Skeleton width={180} height={36} radius={8} />
        </div>
      ) : items.length === 0 && !loadError ? (
        <EmptyState icon="inbox" title="No items yet" line="Add the things you sell first, then check delivery dates here." action={{ label: 'Go to items', href: '/dashboard/inventory' }} />
      ) : (
        <>
          <div className="card stack">
            <h2>One item</h2>
            <div className="report-filters">
              <label>Item
                <select value={itemId} onChange={(e) => chooseItem(e.target.value)}>
                  <option value="">Choose an item</option>{itemOptions}
                </select>
              </label>
              <label>Customer wants<input type="number" min="0" step="any" value={quantity} onChange={(e) => setQuantity(e.target.value)} /></label>
              <label>On hand now<input type="number" min="0" step="any" value={onHand} onChange={(e) => setOnHand(e.target.value)} /></label>
            </div>
            <DatedRows label="Goods coming in" dateLabel="Arrives" rows={receipts} onChange={setReceipts} />
            <DatedRows label="Already promised to others" dateLabel="Due" rows={commitments} onChange={setCommitments} />
            <div className="form-actions">
              <button type="button" className="primary" disabled={busy || !itemId || !(num(quantity) > 0)} onClick={check}>Check and save</button>
            </div>
            {promise && (
              <div className="card" role="status" aria-live="polite">
                <p><strong>{STATUS[promise.status] || promise.status}</strong></p>
                <table>
                  <tbody>
                    <tr><th>Asked for</th><td>{promise.requested_qty}</td></tr>
                    <tr><th>Can promise</th><td>{promise.promised_qty}</td></tr>
                    <tr><th>Earliest date</th><td>{promise.promised_date ? formatDate(promise.promised_date) : '—'}</td></tr>
                    <tr><th>Short by</th><td>{promise.shortfall}</td></tr>
                  </tbody>
                </table>
              </div>
            )}
          </div>

          <div className="card stack">
            <h2>Whole order, in parts</h2>
            <p className="muted">Split an order so each part ships the day its stock is ready. Uses today's stock on hand. Nothing is saved.</p>
            {lines.map((line, i) => (
              <div className="report-filters" key={i}>
                <label>Item<select value={line.item_id} onChange={(e) => setLine(i, { item_id: e.target.value })}><option value="">Choose an item</option>{itemOptions}</select></label>
                <label>Quantity<input type="number" min="0" step="any" value={line.quantity} onChange={(e) => setLine(i, { quantity: e.target.value })} /></label>
                <button type="button" className="small ghost" onClick={() => setLines(lines.filter((_, j) => j !== i))} disabled={lines.length === 1}>Remove</button>
              </div>
            ))}
            <div className="form-actions">
              <button type="button" className="small" onClick={() => setLines([...lines, { item_id: '', quantity: '' }])}>Add a line</button>
              <button type="button" className="primary" disabled={busy || !lines.some((l) => l.item_id && num(l.quantity) > 0)} onClick={planSplit}>Plan the parts</button>
            </div>
            {split && (
              <div className="table-wrap" aria-live="polite">
                {split.parts.length === 0 ? (
                  <EmptyState compact icon="inbox" title="Nothing can ship yet" line="There is no stock for these lines." />
                ) : (
                  <table>
                    <thead><tr><th>Line</th><th>Item</th><th>Quantity</th><th>Ships on</th></tr></thead>
                    <tbody>
                      {split.parts.map((part: any, i: number) => (
                        <tr key={i}><td>{part.line_id}</td><td>{itemName(part.item_id)}</td><td>{part.quantity}</td><td>{formatDate(part.ship_date)}</td></tr>
                      ))}
                    </tbody>
                  </table>
                )}
                {split.unfilled.length > 0 && (
                  <p className="muted">Still short: {split.unfilled.map((row: any) => `${row.line_id} ${itemName(row.item_id)} × ${row.quantity}`).join('; ')}</p>
                )}
              </div>
            )}
          </div>
        </>
      )}
    </div>
  );
}
