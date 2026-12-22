import { FormEvent, useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/inventory.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

type Lot = { id: string; lot_number: string; expiry_date: string | null; received_on: string; quantity: number;
  location_id: string | null; location: string | null; receipt: string | null; days_left: number | null };

// How close a lot is to its expiry, in words and a badge colour
export function expiryBadge(days: number | null) {
  if (days === null || days === undefined) return { tone: '', word: 'No expiry' };
  if (days < 0) return { tone: 'overdue', word: `Expired ${-days} day${days === -1 ? '' : 's'} ago` };
  if (days === 0) return { tone: 'overdue', word: 'Expires today' };
  if (days <= 30) return { tone: 'low', word: `${days} day${days === 1 ? '' : 's'} left` };
  return { tone: 'active', word: `${days} days left` };
}

// Lots panel for the item drawer: turn lot tracking on, see lots first-expiry-first, take stock out of one
export default function LotsPanel({ item, places, onChanged }: { item: any; places: any[]; onChanged: () => void }) {
  const [data, setData] = useState<{ tracks_lots: boolean; on_hand: number; lots: Lot[] } | null>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [using, setUsing] = useState<Lot | null>(null);
  const [tracing, setTracing] = useState<Lot | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setData(await rpc('inventory', 'item_lots', { p_item: item.id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [item.id]);

  useEffect(() => { setData(null); load(); }, [load]);

  const toggle = () => run(async () => {
    if (data?.tracks_lots && !(await confirmDialog(`Stop tracking ${item.name} by lot? Goods in stops asking for lot numbers. Lots already recorded stay.`))) return;
    try {
      await rpc('inventory', 'set_tracks_lots', { p_item: item.id, p_on: !data?.tracks_lots });
      toast.success(data?.tracks_lots ? 'Lot tracking turned off' : 'Lot tracking turned on', { detail: data?.tracks_lots ? undefined : 'Goods in will ask for a lot number and expiry' });
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const inLots = (data?.lots || []).reduce((sum, lot) => sum + Number(lot.quantity), 0);
  const unassigned = Math.max(0, Number(data?.on_hand || 0) - inLots);
  const expiredLots = (data?.lots || []).filter((lot) => lot.days_left !== null && lot.days_left < 0);

  return (
    <>
      <h3 className={styles.section}>Lots and expiry</h3>
      <ErrorNotice message={error} onRetry={load} />
      {!data && !error && <Skeleton height={28} />}
      {data && (
        <div style={{ display: 'grid', gap: 8, marginBottom: 20 }}>
          <div className="row-actions" style={{ justifyContent: 'space-between' }}>
            <span className="muted small">{data.tracks_lots ? 'Tracked by lot. Sales take the soonest expiry first, and expired lots can\'t be sold.' : 'Not tracked by lot. Turn it on for food, medicine or anything with a use-by date.'}</span>
            <span className="row-actions">
              {data.tracks_lots && <button type="button" className="small" onClick={() => setAdding(true)}>Add lot</button>}
              <button type="button" className="small" disabled={busy} aria-busy={busy || undefined} onClick={toggle}>{busy ? 'Saving…' : data.tracks_lots ? 'Stop tracking' : 'Track lots'}</button>
            </span>
          </div>
          {expiredLots.length > 0 && (
            <p className="small" role="note"><span className="badge overdue">{expiredLots.length} expired {expiredLots.length === 1 ? 'lot' : 'lots'}</span> still on the shelf. Take {expiredLots.length === 1 ? 'it' : 'them'} out so they are not sold.</p>
          )}
          {data.lots.length > 0 && (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Lot</th><th>Expiry</th><th className="num">On hand</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {data.lots.map((lot) => {
                    const badge = expiryBadge(lot.days_left);
                    return (
                      <tr key={lot.id}>
                        <td><span className={styles.sku}>{lot.lot_number}</span>
                          <span className="muted small" style={{ display: 'block' }}>in {formatDate(lot.received_on)}{lot.receipt ? ` · ${lot.receipt}` : ''}{lot.location ? ` · ${lot.location}` : ''}</span></td>
                        <td>{lot.expiry_date ? formatDate(lot.expiry_date) : '—'}<span className={`badge ${badge.tone}`} style={{ display: 'table', marginTop: 4 }}>{badge.word}</span></td>
                        <td className="num">{lot.quantity}</td>
                        <td className="row-actions">
                          <button type="button" className="small" aria-label={`Who got lot ${lot.lot_number}`} onClick={() => setTracing(lot)}>Who got it</button>
                          <button type="button" className="small" aria-label={`Take out of lot ${lot.lot_number}`} onClick={() => setUsing(lot)}>Take out</button>
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
          {data.tracks_lots && data.lots.length === 0 && <p className="muted small">No lots yet. They're added when goods arrive, or add one for stock already on the shelf.</p>}
          {data.tracks_lots && unassigned > 0 && <p className="muted small">{unassigned} {item.unit} in stock aren't in a lot yet.</p>}
        </div>
      )}

      {adding && <AddLot item={item} places={places} room={unassigned} onClose={() => setAdding(false)}
        onSaved={async () => { setAdding(false); await load(); toast.success('Lot added'); }} />}
      {tracing && <LotCustomers lot={tracing} onClose={() => setTracing(null)} />}
      {using && <TakeOut lot={using} item={item} onClose={() => setUsing(null)}
        onSaved={async (waiting) => {
          setUsing(null); await load(); onChanged();
          if (waiting) toast.success('Sent for approval', { detail: `${item.name}: the lot stays as it is until an owner or admin approves.` });
          else toast.success(`Taken out of lot ${using.lot_number}`);
        }} />}
    </>
  );
}

// Put stock that's already on the shelf into a lot (doesn't change the stock count)
function AddLot({ item, places, room, onClose, onSaved }: { item: any; places: any[]; room: number; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ lot_number: '', expiry: '', quantity: String(room || ''), location: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('inventory', 'receive_into_lot', { p_item: item.id, p_lot_number: form.lot_number, p_expiry: form.expiry || null,
          p_quantity: Number(form.quantity || 0), p_location: form.location || null });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={`Add a lot of ${item.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted small">For stock already on the shelf. New deliveries get their lot on the Goods in screen.</p>
        <div className="form-grid">
          <label>Lot number<input required maxLength={60} value={form.lot_number} onChange={(e) => setForm({ ...form, lot_number: e.target.value })} /></label>
          <label>Expiry date<input type="date" value={form.expiry} onChange={(e) => setForm({ ...form, expiry: e.target.value })} /></label>
          <label>How many<input type="number" inputMode="numeric" min="1" max={room || undefined} step="1" required value={form.quantity} onChange={(e) => setForm({ ...form, quantity: e.target.value })} /></label>
          {places.length > 1 && (
            <label>Where
              <select value={form.location} onChange={(e) => setForm({ ...form, location: e.target.value })}>
                <option value="">Anywhere</option>
                {places.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
              </select>
            </label>
          )}
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Adding…' : 'Add lot'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// Take stock out of a lot: used, sold, damaged or thrown away when expired
function TakeOut({ lot, item, onClose, onSaved }: { lot: Lot; item: any; onClose: () => void; onSaved: (waiting: boolean) => void }) {
  const [quantity, setQuantity] = useState(String(lot.quantity));
  const [reason, setReason] = useState(lot.days_left !== null && lot.days_left < 0 ? 'Expired, thrown away' : '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const done = await rpc<{ status: string }>('inventory', 'request_stock_change', { p_item: item.id, p_change: -Number(quantity || 0), p_reason: reason || null, p_location: lot.location_id, p_lot: lot.id });
        onSaved(done.status === 'pending');
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={`Take out of lot ${lot.lot_number}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted small">This takes {item.name} out of stock and records it against the lot. {lot.quantity} left in this lot.</p>
        <div className="form-grid">
          <label>How many<input type="number" inputMode="numeric" min="1" max={lot.quantity} step="1" required value={quantity} onChange={(e) => setQuantity(e.target.value)} /></label>
          <label>Why<input required maxLength={200} placeholder="Used, damaged, expired" value={reason} onChange={(e) => setReason(e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Taking out…' : 'Take out'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

type LotSale = { invoice_id: string; number: string; customer: string | null; date: string; quantity: number };

// Recall list: which invoices (and customers) a lot was sold on
function LotCustomers({ lot, onClose }: { lot: Lot; onClose: () => void }) {
  const [sales, setSales] = useState<LotSale[] | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try {
      setSales(await rpc('inventory', 'lot_customers', { p_lot: lot.id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [lot.id]);

  useEffect(() => { load(); }, [load]);

  return (
    <Modal title={`Who got lot ${lot.lot_number}`} onClose={onClose}>
      <p className="muted small">Every sale that took stock from this lot. Use it if you need to recall the lot.</p>
      <ErrorNotice message={error} onRetry={load} />
      {!sales && !error && <Skeleton height={28} />}
      {sales && sales.length === 0 && <p className="muted small">Nothing from this lot has been sold yet.</p>}
      {sales && sales.length > 0 && (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Invoice</th><th>Customer</th><th>Date</th><th className="num">Qty</th></tr></thead>
            <tbody>
              {sales.map((s) => (
                <tr key={s.invoice_id}>
                  <td>{s.number}</td>
                  <td>{s.customer || '—'}</td>
                  <td>{formatDate(s.date)}</td>
                  <td className="num">{s.quantity}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <div className="form-actions"><button type="button" onClick={onClose}>Close</button></div>
    </Modal>
  );
}
