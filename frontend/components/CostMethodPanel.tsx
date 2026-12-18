import { FormEvent, useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/inventory.module.css';

type Method = 'average' | 'fifo' | 'standard';
type Layer = { received_at: string; quantity_in: number; quantity_left: number; unit_cost: number };
type CostInfo = { method: Method; standard_cost: number | null; avg_cost: number; quantity: number; stock_value: number; layers: Layer[] };

const METHODS: { key: Method; label: string; line: string }[] = [
  { key: 'average', label: 'Average', line: 'Each unit out costs the running average of what you paid.' },
  { key: 'fifo', label: 'First in, first out', line: 'Each unit out costs what you paid for the oldest stock still on hand.' },
  { key: 'standard', label: 'Standard cost', line: 'Stock is held at a fixed cost you set. Paying more or less is shown as a price variance.' },
];

// Costing method panel for the item drawer: see how the item is valued and change it
export default function CostMethodPanel({ item, reloadKey, onChanged }: { item: any; reloadKey: number; onChanged: () => void }) {
  const [info, setInfo] = useState<CostInfo | null>(null);
  const [error, setError] = useState('');
  const [changing, setChanging] = useState(false);

  const load = useCallback(async () => {
    try {
      setInfo(await rpc('inventory', 'cost_layers_of', { p_item: item.id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [item.id]);

  useEffect(() => { setInfo(null); load(); }, [load, reloadKey]);

  const current = METHODS.find((row) => row.key === info?.method) || METHODS[0];

  return (
    <>
      <h3 className={styles.section}>How it is costed</h3>
      <ErrorNotice message={error} onRetry={load} />
      {!info && !error && <Skeleton height={28} />}
      {info && (
        <div style={{ display: 'grid', gap: 8, marginBottom: 20 }}>
          <div className="row-actions" style={{ justifyContent: 'space-between' }}>
            <span>
              <strong>{current.label}</strong>
              {info.method === 'standard' && info.standard_cost !== null && <> at {money(info.standard_cost)} each</>}
              <span className="muted small" style={{ display: 'block' }}>{current.line}</span>
            </span>
            <button type="button" className="small" onClick={() => setChanging(true)}>Change</button>
          </div>
          {info.method === 'fifo' && info.layers.length > 0 && (
            <table className="small">
              <thead><tr><th>Bought</th><th className="num">Left</th><th className="num">Cost each</th></tr></thead>
              <tbody>
                {info.layers.map((layer, index) => (
                  <tr key={index}>
                    <td>{formatDate(layer.received_at)}{index === 0 && <span className="badge active" style={{ marginLeft: 6 }}>Used next</span>}</td>
                    <td className="num">{Number(layer.quantity_left)} of {Number(layer.quantity_in)}</td>
                    <td className="num">{money(layer.unit_cost)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}
      {changing && info && (
        <MethodForm item={item} info={info} onClose={() => setChanging(false)}
          onSaved={async () => { await load(); onChanged(); }} />
      )}
    </>
  );
}

function MethodForm({ item, info, onClose, onSaved }: { item: any; info: CostInfo; onClose: () => void; onSaved: () => Promise<void> }) {
  const [method, setMethod] = useState<Method>(info.method);
  const [standard, setStandard] = useState(String(info.standard_cost ?? (Number(info.avg_cost) || '')));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const newValue = Math.round(Number(info.quantity) * Number(standard || 0) * 100) / 100;
  const difference = newValue - Number(info.stock_value);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('inventory', 'set_cost_method', { p_item: item.id, p_method: method, p_standard: method === 'standard' ? Number(standard) : null });
        toast.success('Costing method saved', { detail: `${item.name} now uses ${METHODS.find((row) => row.key === method)?.label.toLowerCase()}.` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={`How ${item.name} is costed`} onClose={onClose}>
      <p className="muted">This changes the cost of what you sell from now on. Past sales keep the cost they had. Only owners and admins can do this.</p>
      <form onSubmit={submit}>
        <div style={{ display: 'grid', gap: 10, marginBottom: 12 }}>
          {METHODS.map((row) => (
            <label key={row.key} style={{ display: 'flex', gap: 10, alignItems: 'flex-start' }}>
              <input type="radio" name="method" checked={method === row.key} onChange={() => setMethod(row.key)} />
              <span><strong>{row.label}</strong><span className="muted small" style={{ display: 'block' }}>{row.line}</span></span>
            </label>
          ))}
        </div>
        {method === 'standard' && (
          <>
            <div className="form-grid">
              <label>Standard cost of each<input required type="number" min="0" step="0.0001" value={standard} onChange={(e) => setStandard(e.target.value)} /></label>
            </div>
            {standard !== '' && Number(info.quantity) > 0 && (
              <p className="small">The {Number(info.quantity)} on hand go from {money(info.stock_value)} to {money(newValue)}
                {Math.round(difference * 100) !== 0 && ` (${difference > 0 ? '+' : ''}${money(difference)} to stock adjustments)`}.</p>
            )}
          </>
        )}
        {method === 'fifo' && info.method !== 'fifo' && Number(info.quantity) > 0 && (
          <p className="small">What you have now becomes the first batch, at {money(Number(info.stock_value) / Number(info.quantity))} each.</p>
        )}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
