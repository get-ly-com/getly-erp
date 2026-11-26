import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { FormEvent, useMemo, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { Lookups, ItemSelect, qty, text } from '@/components/MfgKit';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/manufacturing.module.css';

// New manufacturing order, or a change to a draft one
export function OrderForm({ lookups, boms, order, preset, onClose, onSaved }: {
  lookups: Lookups;
  boms: any[];
  order?: any;
  preset?: { item_id?: string; quantity?: number; due_date?: string; origin?: string };
  onClose: () => void;
  onSaved: (id: string) => void;
}) {
  // Only items with a bill of materials that is made (not a kit) can be ordered
  const makeable = useMemo(() => {
    const ids = new Set(boms.filter((b) => b.kind === 'normal').map((b) => b.item_id));
    return lookups.items.filter((row) => ids.has(row.id));
  }, [boms, lookups.items]);
  const [form, setForm] = useState({
    item_id: text(order?.item_id ?? preset?.item_id),
    bom_id: text(order?.bom_id),
    quantity: text(order?.quantity ?? preset?.quantity ?? 1),
    due_date: text(order?.due_date ?? preset?.due_date),
    location_id: text(order?.location_id ?? lookups.locations.find((row) => row.is_main)?.id),
    origin: text(order?.origin ?? preset?.origin),
    note: text(order?.note)
  });
  const [error, setError] = useState('');
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));
  const versions = boms.filter((b) => b.item_id === form.item_id && b.kind === 'normal').sort((a, b) => b.version - a.version);
  const active = versions.find((b) => b.active);

  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const id = await rpc<string>('mfg', 'save_order', {
          p_order: order?.id || null,
          p_data: {
            item_id: form.item_id,
            bom_id: form.bom_id || null,
            quantity: form.quantity,
            due_date: form.due_date || null,
            location_id: form.location_id || null,
            origin: form.origin || null,
            note: form.note || null
          }
        });
        toast.success(order ? 'Order saved' : 'Order created', { detail: `${qty(form.quantity)} × ${lookups.itemName(form.item_id)}` });
        await onSaved(id);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={order ? 'Edit manufacturing order' : 'New manufacturing order'} onClose={onClose}>
      {lookups.ready && makeable.length === 0 ? (
        <>
          <p>Nothing can be made yet. Add a bill of materials first: it says which parts go into a product and the steps to make it.</p>
          <div className="form-actions">
            <Link href="/dashboard/manufacturing/boms?new=1" className="button primary">New bill of materials</Link>
            <button type="button" onClick={onClose}>Close</button>
          </div>
        </>
      ) : (
        <form onSubmit={submit}>
          <div className="form-grid">
            <div style={{ gridColumn: '1 / -1' }}>
              <ItemSelect items={makeable} value={form.item_id} required label="What to make" blank="Choose a product"
                onChange={(id) => setForm((current) => ({ ...current, item_id: id, bom_id: '' }))} />
            </div>
            <label>How many<input type="number" required min="1" max="1000000" step="1" inputMode="numeric" value={form.quantity} onChange={(e) => set('quantity', e.target.value)} /></label>
            <label>Due<input type="date" value={form.due_date} onChange={(e) => set('due_date', e.target.value)} /></label>
            {versions.length > 1 && (
              <label>Version
                <select value={form.bom_id} onChange={(e) => set('bom_id', e.target.value)}>
                  <option value="">Active version{active ? ` (v${active.version})` : ''}</option>
                  {versions.map((b) => <option key={b.id} value={b.id}>Version {b.version}{b.active ? ' (active)' : ''}</option>)}
                </select>
              </label>
            )}
            <label>Make it at
              <select value={form.location_id} onChange={(e) => set('location_id', e.target.value)}>
                <option value="">Main place</option>
                {lookups.locations.filter((row) => row.active !== false).map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
              </select>
            </label>
            {!order && <label style={{ gridColumn: '1 / -1' }}>What it is for<input maxLength={120} placeholder="e.g. Bluebird Cafés weekly order" value={form.origin} onChange={(e) => set('origin', e.target.value)} /></label>}
            <label style={{ gridColumn: '1 / -1' }}>Note<textarea rows={2} maxLength={1000} value={form.note} onChange={(e) => set('note', e.target.value)} /></label>
          </div>
          <p className="muted">The parts list and the work steps are worked out from the bill of materials. Nothing leaves stock until you record what was made.</p>
          <ErrorNotice message={error} />
          <div className="form-actions">
            <button disabled={busy} aria-busy={busy || undefined} className="primary">{order ? 'Save' : 'Create order'}</button>
            <button type="button" onClick={onClose}>Cancel</button>
          </div>
        </form>
      )}
    </Modal>
  );
}

// Record what came off the line. This takes parts out of stock and posts the cost to the books.
export function ProduceForm({ order, itemName, finish, onClose, onSaved }: {
  order: any;
  itemName: string;
  finish?: boolean;
  onClose: () => void;
  onSaved: () => void;
}) {
  const left = Math.max(0, Number(order.quantity) - Number(order.produced) - Number(order.scrapped));
  const [made, setMade] = useState(text(finish ? left : Math.min(left, 1)));
  const [scrap, setScrap] = useState('0');
  const [done, setDone] = useState(!!finish);
  const [error, setError] = useState('');
  const total = (Number(made) || 0) + (Number(scrap) || 0);
  const closes = done || total >= left;

  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result = await rpc<any>('mfg', 'produce', {
          p_order: order.id,
          p_quantity: Number(made) || 0,
          p_scrap: Number(scrap) || 0,
          p_finish: done
        });
        const bits = [
          result.unit_cost != null ? `${money(result.unit_cost)} each` : '',
          result.checks ? `${result.checks} quality ${result.checks === 1 ? 'check' : 'checks'} to do` : ''
        ].filter(Boolean).join(' · ');
        toast.success(result.done ? (result.on_time ? 'Order finished on time' : 'Order finished') : `Recorded ${qty(result.produced)} made`, { detail: bits || undefined });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={finish ? 'Finish the order' : 'Record what was made'} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">{qty(left)} of {qty(order.quantity)} {itemName} still to make.</p>
        <div className="form-grid">
          <label>Good ones made<input type="number" min="0" max={left} step="1" inputMode="numeric" value={made} onChange={(e) => setMade(e.target.value)} /></label>
          <label>Scrapped<input type="number" min="0" max={left} step="1" inputMode="numeric" value={scrap} onChange={(e) => setScrap(e.target.value)} /></label>
          <label className={s.check} style={{ gridColumn: '1 / -1' }}>
            <input type="checkbox" checked={done} onChange={(e) => setDone(e.target.checked)} /> This finishes the order, even if fewer were made
          </label>
        </div>
        <p className="muted">The parts are taken out of stock, the finished {itemName} go into stock at cost, and the cost is posted to your books.{closes ? ' The order will be marked done.' : ''}</p>
        {total > left && <p className="error">That is more than the {qty(left)} left on this order.</p>}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy || total > left || (total === 0 && !done)} aria-busy={busy || undefined} className="primary">{closes ? 'Record and finish' : 'Record'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
