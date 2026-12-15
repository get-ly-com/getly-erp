import { useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav from '@/components/InventoryNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

// "Pick waves": group open orders into pick waves by cut-off and zone, within a line and unit limit.
// POST /api/inventory/wave-plans/preview, POST /api/inventory/wave-plans, GET /api/inventory/wave-plans/:id

type Order = { id: string; zone: string; cut_off: string; priority: string; lines: string; units: string; allow_split: boolean };

const REASONS: Record<string, string> = {
  missing_id: 'No order number',
  duplicate_order: 'Order listed twice',
  missing_zone: 'No zone',
  missing_cutoff: 'No cut-off time',
  invalid_priority: 'Priority is not a number',
  invalid_lines: 'Lines must be a whole number',
  invalid_units: 'Units must be zero or more',
  empty_order: 'No lines or units',
  exceeds_wave_capacity: 'Too big for one wave and splitting is off'
};

const blank = (): Order => ({ id: '', zone: '', cut_off: '', priority: '1', lines: '', units: '', allow_split: false });
const when = (value: string) => (value ? new Date(value).toLocaleString() : '—');

export default function Waves() {
  return <AppShell><WavesApp /></AppShell>;
}

function WavesApp() {
  const [orders, setOrders] = useState<Order[]>([blank()]);
  const [maxLines, setMaxLines] = useState('50');
  const [maxUnits, setMaxUnits] = useState('500');
  const [name, setName] = useState('');
  const [plan, setPlan] = useState<any>(null);
  const [savedId, setSavedId] = useState('');
  const [lookupId, setLookupId] = useState('');
  const [saved, setSaved] = useState<any>(null);
  const [loadingSaved, setLoadingSaved] = useState(false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const set = (index: number, patch: Partial<Order>) => { setOrders(orders.map((row, i) => (i === index ? { ...row, ...patch } : row))); setPlan(null); setSavedId(''); };

  const body = () => ({
    max_lines: Number(maxLines),
    max_units: Number(maxUnits),
    orders: orders.map((row) => ({
      id: row.id.trim(),
      zone: row.zone,
      cut_off: row.cut_off ? new Date(row.cut_off).toISOString() : '',
      priority: Number(row.priority),
      lines: Number(row.lines || 0),
      units: Number(row.units || 0),
      allow_split: row.allow_split
    }))
  });

  const preview = () => run(async () => {
    try {
      setPlan(await api.post('/api/inventory/wave-plans/preview', body()));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  });

  const save = () => run(async () => {
    try {
      const result = await api.post('/api/inventory/wave-plans', { ...body(), name: name.trim() });
      setPlan(result);
      setSavedId(result.id);
      setError('');
      toast.success('Wave plan saved', { detail: `${result.waveCount} ${result.waveCount === 1 ? 'wave' : 'waves'}` });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const open = async (id: string) => {
    setLoadingSaved(true);
    try {
      setSaved(await api.get(`/api/inventory/wave-plans/${encodeURIComponent(id.trim())}`));
      setError('');
    } catch (err: any) {
      setSaved(null);
      setError(err.message);
    } finally {
      setLoadingSaved(false);
    }
  };

  const ready = orders.some((row) => row.id.trim()) && Number(maxLines) >= 1 && Number(maxUnits) >= 1;

  return (
    <div className="stack">
      <PageHead title="Pick waves" line="Group orders into pick waves by cut-off time and zone, so pickers walk each zone once per wave." />
      <InventoryNav />
      {error && <ErrorNotice message={error} />}

      <div className="card stack">
        <h2>Wave size</h2>
        <div className="report-filters">
          <label>Most lines per wave<input type="number" min="1" step="1" value={maxLines} onChange={(e) => setMaxLines(e.target.value)} /></label>
          <label>Most units per wave<input type="number" min="1" step="1" value={maxUnits} onChange={(e) => setMaxUnits(e.target.value)} /></label>
        </div>

        <h2>Orders to pick</h2>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Order</th><th>Zone</th><th>Cut-off</th><th>Priority</th><th>Lines</th><th>Units</th><th>Can split</th><th /></tr></thead>
            <tbody>
              {orders.map((row, i) => (
                <tr key={i}>
                  <td><input aria-label="Order" value={row.id} placeholder="SO-1001" onChange={(e) => set(i, { id: e.target.value })} /></td>
                  <td><input aria-label="Zone" value={row.zone} placeholder="A" onChange={(e) => set(i, { zone: e.target.value })} /></td>
                  <td><input aria-label="Cut-off" type="datetime-local" value={row.cut_off} onChange={(e) => set(i, { cut_off: e.target.value })} /></td>
                  <td><input aria-label="Priority" type="number" value={row.priority} onChange={(e) => set(i, { priority: e.target.value })} style={{ width: 70 }} /></td>
                  <td><input aria-label="Lines" type="number" min="0" step="1" value={row.lines} onChange={(e) => set(i, { lines: e.target.value })} style={{ width: 70 }} /></td>
                  <td><input aria-label="Units" type="number" min="0" value={row.units} onChange={(e) => set(i, { units: e.target.value })} style={{ width: 80 }} /></td>
                  <td><input aria-label="Can split" type="checkbox" checked={row.allow_split} onChange={(e) => set(i, { allow_split: e.target.checked })} /></td>
                  <td><button type="button" className="small ghost" disabled={orders.length === 1} onClick={() => setOrders(orders.filter((_, j) => j !== i))}>Remove</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <p className="muted small">Priority 1 is picked first.</p>
        <div className="form-actions">
          <button type="button" className="small" onClick={() => setOrders([...orders, blank()])}>Add an order</button>
          <button type="button" className="primary" disabled={busy || !ready} onClick={preview}>Preview waves</button>
        </div>
      </div>

      {plan && (
        <div className="card stack" aria-live="polite">
          <h2>{savedId ? 'Saved plan' : 'Preview'}</h2>
          {plan.waves.length === 0 ? (
            <EmptyState compact icon="inbox" title="No waves" line="None of these orders could be planned. See the reasons below." />
          ) : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Wave</th><th>Cut-off</th><th>Zone</th><th>Lines</th><th>Units</th><th>Orders</th></tr></thead>
                <tbody>
                  {plan.waves.map((wave: any) => (
                    <tr key={wave.waveNumber}>
                      <td>{wave.waveNumber}</td><td>{when(wave.cutOff)}</td><td>{wave.zone}</td><td>{wave.lines}</td><td>{wave.units}</td>
                      <td className="wrap">{wave.orders.map((o: any) => `${o.orderId}${o.partial ? ' (part)' : ''}`).join(', ')}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          {plan.leftOut.length > 0 && (
            <>
              <h3>Left out</h3>
              <ul>{plan.leftOut.map((row: any, i: number) => <li key={i}>{row.orderId ?? 'Unnamed order'}: {REASONS[row.reason] || row.reason}</li>)}</ul>
            </>
          )}
          {!savedId && (
            <div className="report-filters">
              <label>Plan name<input value={name} placeholder="Monday morning" onChange={(e) => setName(e.target.value)} /></label>
              <button type="button" className="primary" disabled={busy || !name.trim() || !ready} onClick={save}>Save plan</button>
            </div>
          )}
          {savedId && <p className="muted small">Plan reference: {savedId}</p>}
        </div>
      )}

      <div className="card stack">
        <h2>Open a saved plan</h2>
        <div className="report-filters">
          <label>Plan reference<input value={lookupId} onChange={(e) => setLookupId(e.target.value)} /></label>
          <button type="button" disabled={!lookupId.trim() || loadingSaved} onClick={() => open(lookupId)}>Open</button>
        </div>
        {loadingSaved ? <SkeletonTable rows={3} columns={5} /> : saved && (
          saved.orders.length === 0 ? <EmptyState compact icon="inbox" title="This plan has no orders" /> : (
            <div className="table-wrap">
              <p><strong>{saved.name}</strong> <span className="muted small">up to {saved.max_lines} lines and {saved.max_units} units per wave</span></p>
              <table>
                <thead><tr><th>Wave</th><th>Zone</th><th>Cut-off</th><th>Order</th><th>Lines</th><th>Units</th></tr></thead>
                <tbody>
                  {saved.orders.map((row: any) => (
                    <tr key={row.id}><td>{row.wave_number}</td><td>{row.zone}</td><td>{when(row.cut_off)}</td><td>{row.order_id}{row.partial ? ' (part)' : ''}</td><td>{row.lines}</td><td>{row.units}</td></tr>
                  ))}
                </tbody>
              </table>
            </div>
          )
        )}
      </div>
    </div>
  );
}
