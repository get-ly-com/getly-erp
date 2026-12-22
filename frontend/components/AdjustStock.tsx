import { FormEvent, useEffect, useState } from 'react';
import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export const levelAt = (item: any, placeId: string) =>
  (item.levels || []).find((level: any) => level.location_id === placeId)?.quantity || 0;

type Rules = { mode: 'off' | 'all' | 'over'; limit: number; places: string[] | null };
export type ChangeResult = { id: string; number: number; status: 'applied' | 'pending' };

// One change to an item's stock. The database does it at once, or holds it for approval (migration 8960).
export default function AdjustStock({ item, places, onClose, onSaved }: { item: any; places: any[]; onClose: () => void; onSaved: () => Promise<void> | void }) {
  const [change, setChange] = useState('');
  const [unitCostValue, setUnitCost] = useState('');
  const [reason, setReason] = useState('');
  const [place, setPlace] = useState('');
  const [rules, setRules] = useState<Rules | null>(null);
  const [error, setError] = useState('');
  const adding = Number(change) > 0;
  const average = Number(item.avg_cost);
  const value = adding
    ? Number(change) * (unitCostValue === '' ? average : Number(unitCostValue))
    : item.quantity + Number(change) === 0 ? -Number(item.stock_value) : (Number(item.stock_value) * Number(change)) / (item.quantity || 1);
  const choosable = places.filter((row) => (row.active || levelAt(item, row.id) > 0) && (!rules?.places || rules.places.includes(row.id)));
  const assigned = Boolean(rules?.places);

  useEffect(() => { rpc<Rules>('inventory', 'my_stock_rules').then(setRules).catch(() => setRules(null)); }, []);
  // Someone who works at certain places picks one of them
  useEffect(() => { if (assigned && !place && choosable.length) setPlace(choosable[0].id); }, [assigned, choosable.length]);

  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const done = await rpc<ChangeResult>('inventory', 'request_stock_change', {
          p_item: item.id, p_change: Number(change), p_reason: reason || null,
          p_unit_cost: adding && unitCostValue !== '' ? Number(unitCostValue) : null, p_location: place || null
        });
        await onSaved();
        if (done.status === 'pending') toast.success('Sent for approval', { detail: `${item.name}: stock stays as it is until an owner or admin approves.` });
        else toast.success('Stock adjusted', { detail: item.name });
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={`Adjust ${item.name}`} onClose={onClose}>
      <p>On hand: {item.quantity} {item.unit}{Number(item.stock_value) > 0 && `, worth ${money(item.stock_value)}`}</p>
      {places.length > 1 && <PlaceBreakdown item={item} places={places} />}
      <p className="muted">
        For damage, returns and one-off fixes. To count a whole shelf or store, use Stock counts. Stock you buy from a supplier
        goes on a bill in Accounting, so it's paid and costed together.
      </p>
      {rules && rules.mode !== 'off' && (
        <p className="muted">
          {rules.mode === 'all' ? 'An owner or admin approves every stock change.' : `Changes worth ${money(rules.limit)} or more, and items with no cost, wait for an owner or admin.`}{' '}
          <Link href="/dashboard/inventory/adjustments">See stock changes</Link>
        </p>
      )}
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Change (use a minus for stock going out)<input required type="number" step="1" value={change} onChange={(e) => setChange(e.target.value)} /></label>
          {adding && (
            <label>Cost of each<input type="number" min="0" step="0.0001" placeholder={average ? `${average} (average)` : 'Unknown'} value={unitCostValue} onChange={(e) => setUnitCost(e.target.value)} /></label>
          )}
          {places.length > 1 && (
            <label>Where
              <select required={assigned} value={place} onChange={(e) => setPlace(e.target.value)}>
                {!assigned && <option value="">{Number(change) < 0 ? 'Wherever it is (main warehouse first)' : places.find((row) => row.is_main)?.name || 'Main warehouse'}</option>}
                {choosable.map((row) => <option key={row.id} value={row.id}>{row.name} ({levelAt(item, row.id)})</option>)}
              </select>
            </label>
          )}
          <label>Reason<input required={rules?.mode === 'all'} maxLength={200} value={reason} onChange={(e) => setReason(e.target.value)} /></label>
        </div>
        {Number(change) !== 0 && Math.round(value * 100) !== 0 && (
          <p className="muted">{money(Math.abs(value))} {value > 0 ? 'added to' : 'taken off'} stock value, against Stock Adjustments.</p>
        )}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">{busy ? 'Saving…' : rules?.mode === 'all' ? 'Send for approval' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function PlaceBreakdown({ item, places }: { item: any; places: any[] }) {
  const held = places.filter((row) => levelAt(item, row.id) > 0);
  if (!held.length) return <p className="muted">None in any place.</p>;
  return (
    <p className="muted">
      {held.map((row) => `${row.name}: ${levelAt(item, row.id)}`).join(' · ')}
    </p>
  );
}
