import { FormEvent, useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/inventory.module.css';

type Status = 'good' | 'damaged' | 'quarantine' | 'on_hold';
type Place = { location_id: string; location: string; on_hand: number; good: number; damaged: number; quarantine: number; on_hold: number };
type Move = { at: string; location: string | null; from: string; to: string; quantity: number; note: string | null };

const WORDS: Record<string, string> = { good: 'Good', damaged: 'Damaged', quarantine: 'Quarantine', on_hold: 'On hold', gone: 'Used up' };
const HELD: Status[] = ['damaged', 'quarantine', 'on_hold'];

// Stock status panel for the item drawer: good and held stock at each place, and moving units between them
export default function StockStatusPanel({ item, reloadKey }: { item: any; reloadKey: number }) {
  const [data, setData] = useState<{ places: Place[]; moves: Move[] } | null>(null);
  const [error, setError] = useState('');
  const [changing, setChanging] = useState<Place | null>(null);

  const load = useCallback(async () => {
    try {
      setData(await rpc('inventory', 'item_statuses', { p_item: item.id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [item.id]);

  useEffect(() => { setData(null); load(); }, [load, reloadKey]);

  const held = (data?.places || []).reduce((sum, row) => sum + row.damaged + row.quarantine + row.on_hold, 0);

  return (
    <>
      <h3 className={styles.section}>Stock status</h3>
      <ErrorNotice message={error} onRetry={load} />
      {!data && !error && <Skeleton height={28} />}
      {data && data.places.length === 0 && <p className="muted small" style={{ marginBottom: 20 }}>No stock on hand.</p>}
      {data && data.places.length > 0 && (
        <div style={{ display: 'grid', gap: 8, marginBottom: 20 }}>
          <span className="muted small">
            {held > 0 ? `${held} held back. Sales and deliveries only take good stock.` : 'All stock is good. Mark units damaged, in quarantine or on hold to stop them being sold.'}
          </span>
          <table className="small">
            <thead><tr><th>Place</th><th className="num">Good</th>{HELD.map((s) => <th key={s} className="num">{WORDS[s]}</th>)}<th /></tr></thead>
            <tbody>
              {data.places.map((row) => (
                <tr key={row.location_id}>
                  <td>{row.location}</td>
                  <td className="num"><strong>{row.good}</strong></td>
                  {HELD.map((s) => <td key={s} className="num">{row[s] ? <span className="badge low">{row[s]}</span> : '—'}</td>)}
                  <td className="num"><button type="button" className="small" onClick={() => setChanging(row)}>Change</button></td>
                </tr>
              ))}
            </tbody>
          </table>
          {data.moves.length > 0 && (
            <details>
              <summary className="small">Recent status changes</summary>
              <ul className="small" style={{ margin: '6px 0 0', paddingLeft: 18 }}>
                {data.moves.map((move, index) => (
                  <li key={index}>
                    {formatDate(move.at)}: {move.quantity} {WORDS[move.from]?.toLowerCase()} → {WORDS[move.to]?.toLowerCase()}
                    {move.location && ` at ${move.location}`}{move.note && <span className="muted"> ({move.note})</span>}
                  </li>
                ))}
              </ul>
            </details>
          )}
        </div>
      )}
      {changing && <StatusForm item={item} place={changing} onClose={() => setChanging(null)} onSaved={load} />}
    </>
  );
}

function StatusForm({ item, place, onClose, onSaved }: { item: any; place: Place; onClose: () => void; onSaved: () => Promise<void> }) {
  const [from, setFrom] = useState<Status>('good');
  const [to, setTo] = useState<Status>('damaged');
  const [quantity, setQuantity] = useState('');
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const options: Status[] = ['good', ...HELD];
  const most = Number(place[from]);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('inventory', 'change_stock_status', { p_item: item.id, p_location: place.location_id, p_from: from, p_to: to, p_quantity: Number(quantity), p_note: note || null });
        toast.success('Status changed', { detail: `${quantity} ${item.name} now ${WORDS[to].toLowerCase()} at ${place.location}.` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={`Change status at ${place.location}`} onClose={onClose}>
      <p className="muted">Held stock stays on hand and keeps its value, but sales and deliveries can't take it. To get rid of damaged stock, write it off with Adjust: damaged units go first.</p>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>From
            <select value={from} onChange={(e) => { const next = e.target.value as Status; setFrom(next); if (next === to) setTo(next === 'good' ? 'damaged' : 'good'); }}>
              {options.map((s) => <option key={s} value={s} disabled={!place[s]}>{WORDS[s]} ({place[s]})</option>)}
            </select>
          </label>
          <label>To
            <select value={to} onChange={(e) => setTo(e.target.value as Status)}>
              {options.filter((s) => s !== from).map((s) => <option key={s} value={s}>{WORDS[s]}</option>)}
            </select>
          </label>
          <label>How many<input required type="number" min="1" max={most} step="1" value={quantity} onChange={(e) => setQuantity(e.target.value)} /></label>
          <label>Note<input maxLength={500} placeholder="Optional, e.g. crushed in transit" value={note} onChange={(e) => setNote(e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy || most <= 0} aria-busy={busy || undefined} className="primary">{busy ? 'Saving…' : 'Change status'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
