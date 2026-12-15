import { useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav from '@/components/InventoryNav';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

// Cross-dock: send goods arriving today straight to orders waiting for them, skipping the shelf.
// POST /api/inventory/warehouse/cross-dock/plan (nothing is saved)

type Line = { id: string; sku: string; qty: string; due: string };
type Item = { id: string; name: string; sku?: string };

const blank = (): Line => ({ id: '', sku: '', qty: '', due: '' });

export default function CrossDock() {
  return <AppShell><CrossDockApp /></AppShell>;
}

function LineTable({ title, lines, onChange, withDue, idLabel }: {
  title: string; lines: Line[]; onChange: (lines: Line[]) => void; withDue?: boolean; idLabel: string;
}) {
  const set = (i: number, patch: Partial<Line>) => onChange(lines.map((row, j) => (j === i ? { ...row, ...patch } : row)));
  return (
    <>
      <h2>{title}</h2>
      <div className="table-wrap">
        <table>
          <thead><tr><th>{idLabel}</th><th>Item code</th><th>Quantity</th>{withDue && <th>Needed by</th>}<th /></tr></thead>
          <tbody>
            {lines.map((row, i) => (
              <tr key={i}>
                <td><input aria-label={idLabel} value={row.id} onChange={(e) => set(i, { id: e.target.value })} /></td>
                <td><input aria-label="Item code" list="cross-dock-skus" value={row.sku} onChange={(e) => set(i, { sku: e.target.value })} /></td>
                <td><input aria-label="Quantity" type="number" min="0" step="any" value={row.qty} onChange={(e) => set(i, { qty: e.target.value })} style={{ width: 90 }} /></td>
                {withDue && <td><input aria-label="Needed by" type="date" value={row.due} onChange={(e) => set(i, { due: e.target.value })} /></td>}
                <td><button type="button" className="small ghost" disabled={lines.length === 1} onClick={() => onChange(lines.filter((_, j) => j !== i))}>Remove</button></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <div><button type="button" className="small" onClick={() => onChange([...lines, blank()])}>Add a line</button></div>
    </>
  );
}

function CrossDockApp() {
  const [items, setItems] = useState<Item[]>([]);
  const [inbound, setInbound] = useState<Line[]>([blank()]);
  const [outbound, setOutbound] = useState<Line[]>([blank()]);
  const [plan, setPlan] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  // Item codes only feed the suggestions list, so a failure here does not block the screen
  useEffect(() => {
    api.get('/api/inventory/items').then((rows) => setItems(Array.isArray(rows) ? rows : rows?.items || [])).catch(() => setItems([]));
  }, []);

  const clean = (lines: Line[], withDue: boolean) => lines
    .filter((row) => row.id.trim() || row.sku.trim())
    .map((row) => ({ id: row.id.trim(), sku: row.sku.trim(), qty: Number(row.qty), ...(withDue && row.due ? { due: row.due } : {}) }));

  const planIt = () => run(async () => {
    try {
      setPlan(await api.post('/api/inventory/warehouse/cross-dock/plan', { inbound: clean(inbound, false), outbound: clean(outbound, true) }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  });

  const update = (setter: (lines: Line[]) => void) => (lines: Line[]) => { setter(lines); setPlan(null); };

  return (
    <div className="stack">
      <PageHead title="Cross-dock" line="Send goods arriving today straight to the orders waiting for them. Whatever is left goes on the shelf." />
      <InventoryNav />
      {error && <ErrorNotice message={error} />}
      <datalist id="cross-dock-skus">
        {items.filter((item) => item.sku).map((item) => <option key={item.id} value={item.sku}>{item.name}</option>)}
      </datalist>

      <div className="card stack">
        <LineTable title="Arriving" idLabel="Delivery line" lines={inbound} onChange={update(setInbound)} />
        <LineTable title="Waiting to go out" idLabel="Order line" lines={outbound} onChange={update(setOutbound)} withDue />
        <p className="muted small">Orders needed soonest are filled first.</p>
        <div className="form-actions">
          <button type="button" className="primary" disabled={busy || !inbound.some((r) => r.sku.trim())} onClick={planIt}>Plan cross-dock</button>
        </div>
      </div>

      {plan && (
        <div className="card stack" aria-live="polite">
          <h2>Straight to dispatch</h2>
          {plan.dispatch.length === 0 ? (
            <EmptyState compact icon="inbox" title="Nothing to cross-dock" line="No arriving goods match an order waiting to go out." />
          ) : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Delivery line</th><th>Order line</th><th>Item code</th><th>Quantity</th></tr></thead>
                <tbody>{plan.dispatch.map((row: any, i: number) => <tr key={i}><td>{row.inbound_id}</td><td>{row.outbound_id}</td><td>{row.sku}</td><td>{row.qty}</td></tr>)}</tbody>
              </table>
            </div>
          )}
          <h2>To the shelf</h2>
          {plan.putaway.length === 0 ? <p className="muted">Nothing left over.</p> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Delivery line</th><th>Item code</th><th>Quantity</th></tr></thead>
                <tbody>{plan.putaway.map((row: any, i: number) => <tr key={i}><td>{row.inbound_id}</td><td>{row.sku}</td><td>{row.qty}</td></tr>)}</tbody>
              </table>
            </div>
          )}
          {plan.unmet.length > 0 && (
            <>
              <h2>Orders still short</h2>
              <ul>{plan.unmet.map((row: any, i: number) => <li key={i}>{row.outbound_id}: {row.qty} × {row.sku}</li>)}</ul>
            </>
          )}
          <p className="muted small">This plan is not saved.</p>
        </div>
      )}
    </div>
  );
}
