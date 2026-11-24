import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import Drawer from '@/components/Drawer';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonText } from '@/components/Skeleton';
import { InvoiceStatus, useCustomers } from '@/components/SubscriptionForms';
import { toast } from '@/components/Toast';
import { api, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/subscriptions.module.css';

// Rentals: equipment lent out for a while, priced by the hour, day, week or month, with a deposit.
// A rental goes quote → reserved → picked up (late once the return time passes) → returned.

export const RENTAL_LABELS: Record<string, string> = {
  quote: 'Quote', reserved: 'Reserved', picked_up: 'Out', late: 'Late', returned: 'Returned', cancelled: 'Cancelled'
};
const RENTAL_CLASS: Record<string, string> = {
  quote: 'new', reserved: 'scheduled', picked_up: 'in_progress', late: 'overdue', returned: 'done', cancelled: 'cancelled'
};

export function RentalStatus({ status }: { status: string }) {
  return <span className={`badge ${RENTAL_CLASS[status] || ''}`}>{RENTAL_LABELS[status] || status}</span>;
}

const UNIT_WORD: Record<string, string> = { hour: 'hour', day: 'day', week: 'week', month: 'month' };
export const priceLine = (item: any) =>
  (['hour', 'day', 'week', 'month'] as const).filter((unit) => item[`price_${unit}`] !== null && item[`price_${unit}`] !== undefined)
    .map((unit) => `${money(item[`price_${unit}`])}/${UNIT_WORD[unit]}`).join(' · ');

// datetime-local works in the viewer's own time; the database stores an exact moment
export const toLocalInput = (value?: string | Date | null) => {
  if (!value) return '';
  const date = new Date(value);
  return new Date(date.getTime() - date.getTimezoneOffset() * 60000).toISOString().slice(0, 16);
};
const fromLocalInput = (value: string) => (value ? new Date(value).toISOString() : null);
export const when = (value?: string | null) =>
  value ? new Date(value).toLocaleString(undefined, { weekday: 'short', day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit' }) : '—';

const blank = (value: any) => (value === null || value === undefined ? '' : String(value));
const plural = (count: number, word: string) => `${count} ${word}${count === 1 ? '' : 's'}`;

// ---------- Rental item ----------

export function RentalItemForm({ item, onClose, onSaved }: { item?: any; onClose: () => void; onSaved: () => void }) {
  const [taxes, setTaxes] = useState<any[]>([]);
  const [form, setForm] = useState({
    name: blank(item?.name), description: blank(item?.description), units: blank(item?.units ?? 1),
    price_hour: blank(item?.price_hour), price_day: blank(item?.price_day), price_week: blank(item?.price_week), price_month: blank(item?.price_month),
    deposit: Number(item?.deposit) ? blank(item?.deposit) : '', late_fee_per_day: Number(item?.late_fee_per_day) ? blank(item?.late_fee_per_day) : '',
    tax_rate_id: blank(item?.tax_rate_id), item_id: blank(item?.item_id)
  });
  const [error, setError] = useState('');
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));
  useEffect(() => {
    api.get('/api/accounting/tax-rates').then((list) => setTaxes(list || [])).catch(() => setTaxes([]));
  }, []);

  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('billing', 'save_rental_item', { p_id: item?.id || null, p_data: { ...form, item_id: form.item_id || null, tax_rate_id: form.tax_rate_id || null } });
        toast.success(item ? 'Rental item saved' : 'Rental item added', { detail: `${form.name} · ${plural(Number(form.units), 'unit')} to rent out` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={item ? `Edit ${item.name}` : 'New rental item'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Name<input required maxLength={120} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="Espresso machine" /></label>
          <label>How many you own<input type="number" required min={1} max={100000} step={1} value={form.units} onChange={(e) => set('units', e.target.value)} /></label>
          <label>Deposit per unit<input type="number" min="0" step="0.01" placeholder="None" value={form.deposit} onChange={(e) => set('deposit', e.target.value)} /></label>
          <label>Late fee per day<input type="number" min="0" step="0.01" placeholder="None" value={form.late_fee_per_day} onChange={(e) => set('late_fee_per_day', e.target.value)} /></label>
          {taxes.length > 0 && (
            <label>Tax
              <select value={form.tax_rate_id} onChange={(e) => set('tax_rate_id', e.target.value)}>
                <option value="">No tax</option>
                {taxes.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
              </select>
            </label>
          )}
        </div>
        <fieldset className={s.fieldset}>
          <legend>Prices (fill in at least one)</legend>
          <div className="form-grid">
            <label>Per hour<input type="number" min="0" step="0.01" value={form.price_hour} onChange={(e) => set('price_hour', e.target.value)} /></label>
            <label>Per day<input type="number" min="0" step="0.01" value={form.price_day} onChange={(e) => set('price_day', e.target.value)} /></label>
            <label>Per week<input type="number" min="0" step="0.01" value={form.price_week} onChange={(e) => set('price_week', e.target.value)} /></label>
            <label>Per month<input type="number" min="0" step="0.01" value={form.price_month} onChange={(e) => set('price_month', e.target.value)} /></label>
          </div>
          <p className="muted small" style={{ margin: 0 }}>Each rental is charged whichever of these works out cheapest for the customer.</p>
        </fieldset>
        <label style={{ marginTop: 14 }}>Description<textarea rows={2} maxLength={1000} value={form.description} onChange={(e) => set('description', e.target.value)} /></label>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button disabled={busy} className="primary">{item ? 'Save' : 'Add item'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// ---------- Rental order ----------

type Line = { rental_item_id: string; quantity: string };

function QuoteLine({ line, items, from, to, skip }: { line: Line; items: any[]; from: string; to: string; skip?: string }) {
  const [quote, setQuote] = useState<any>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    setQuote(null);
    setError('');
    if (!line.rental_item_id || !from || !to || new Date(to) <= new Date(from)) return;
    let live = true;
    const timer = setTimeout(() => {
      rpc('billing', 'rental_quote', { p_item: line.rental_item_id, p_from: fromLocalInput(from), p_to: fromLocalInput(to), p_skip_order: skip || null })
        .then((data) => live && setQuote(data))
        .catch((err) => live && setError(err.message));
    }, 200);
    return () => { live = false; clearTimeout(timer); };
  }, [line.rental_item_id, from, to, skip]);
  if (error) return <span className="error small" style={{ gridColumn: '1 / -1', marginTop: -4 }}>{error}</span>;
  if (!quote?.price) return null;
  const qty = Number(line.quantity || 0);
  const free = Number(quote.units) - Number(quote.booked);
  const item = items.find((row) => row.id === line.rental_item_id);
  return (
    <span className="small" style={{ gridColumn: '1 / -1', marginTop: -4, color: qty > free ? 'var(--danger)' : 'var(--muted)' }}>
      {plural(quote.price.units, quote.price.unit)} × {money(quote.price.unit_amount)} = <strong>{money(Number(quote.price.amount) * qty)}</strong>
      {Number(quote.deposit) > 0 ? ` · ${money(Number(quote.deposit) * qty)} deposit` : ''}
      {' · '}{qty > free ? `Only ${Math.max(free, 0)} of ${quote.units} free for these dates` : `${free} of ${quote.units} ${item?.name ? 'free' : ''} for these dates`}
    </span>
  );
}

export function RentalOrderForm({ order, items, onClose, onSaved }: { order?: any; items: any[]; onClose: () => void; onSaved: (id: string) => void }) {
  const customers = useCustomers();
  const tomorrow = new Date();
  tomorrow.setDate(tomorrow.getDate() + 1);
  tomorrow.setHours(9, 0, 0, 0);
  const later = new Date(tomorrow);
  later.setDate(later.getDate() + 7);
  const [form, setForm] = useState({
    customer_id: blank(order?.customer_id), pickup_at: order ? toLocalInput(order.pickup_at) : toLocalInput(tomorrow),
    return_at: order ? toLocalInput(order.return_at) : toLocalInput(later), notes: blank(order?.notes), reserve: order ? order.status === 'reserved' : true
  });
  const [lines, setLines] = useState<Line[]>(order?.lines?.length
    ? order.lines.map((line: any) => ({ rental_item_id: line.rental_item_id, quantity: String(line.quantity) }))
    : [{ rental_item_id: '', quantity: '1' }]);
  const [error, setError] = useState('');
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));
  const setLine = (index: number, patch: Partial<Line>) => setLines((rows) => rows.map((row, n) => (n === index ? { ...row, ...patch } : row)));
  const usable = items.filter((item) => item.is_active);

  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const id = await rpc<string>('billing', 'save_rental_order', {
          p_id: order?.id || null,
          p_data: {
            customer_id: form.customer_id, pickup_at: fromLocalInput(form.pickup_at), return_at: fromLocalInput(form.return_at), notes: form.notes,
            reserve: form.reserve, lines: lines.map((line) => ({ rental_item_id: line.rental_item_id, quantity: Number(line.quantity) }))
          }
        });
        const name = customers?.find((row) => row.id === form.customer_id)?.name || 'the customer';
        toast.success(order ? 'Rental saved' : form.reserve ? 'Rental reserved' : 'Quote saved', {
          detail: form.reserve ? `Held for ${name} from ${when(fromLocalInput(form.pickup_at))}.` : `Nothing is held until you reserve it for ${name}.`
        });
        await onSaved(id);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={order ? `Edit ${order.number}` : 'New rental'} onClose={onClose}>
      {usable.length === 0 ? (
        <>
          <p>Add the things you rent out first, with how many you own and their prices.</p>
          <div className="form-actions">
            <Link className="button primary" href="/dashboard/subscriptions/items?new=1">New rental item</Link>
            <button type="button" onClick={onClose}>Cancel</button>
          </div>
        </>
      ) : (
        <form onSubmit={submit}>
          <div className="form-grid">
            <label style={{ gridColumn: '1 / -1' }}>Customer
              <select required value={form.customer_id} onChange={(e) => set('customer_id', e.target.value)}>
                <option value="">{customers ? 'Choose a customer' : 'Loading customers…'}</option>
                {(customers || []).map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
              </select>
            </label>
            <label>Pickup<input type="datetime-local" required value={form.pickup_at} onChange={(e) => set('pickup_at', e.target.value)} /></label>
            <label>Return<input type="datetime-local" required min={form.pickup_at} value={form.return_at} onChange={(e) => set('return_at', e.target.value)} /></label>
          </div>
          <fieldset className={s.fieldset}>
            <legend>Items</legend>
            <div className={s.lines}>
              {lines.map((line, index) => (
                <div key={index} className={s.line}>
                  <label>{index === 0 ? 'Item' : `Item ${index + 1}`}
                    <select required value={line.rental_item_id} onChange={(e) => setLine(index, { rental_item_id: e.target.value })}>
                      <option value="">Choose an item</option>
                      {usable.map((item) => (
                        <option key={item.id} value={item.id} disabled={lines.some((row, n) => n !== index && row.rental_item_id === item.id)}>{item.name} · {priceLine(item)}</option>
                      ))}
                    </select>
                  </label>
                  <label>Quantity<input type="number" required min={1} step={1} value={line.quantity} onChange={(e) => setLine(index, { quantity: e.target.value })} /></label>
                  <button type="button" className={s.iconButton} aria-label="Remove this item" disabled={lines.length === 1} onClick={() => setLines((rows) => rows.filter((_, n) => n !== index))}><Icon name="x" size={16} /></button>
                  <QuoteLine line={line} items={items} from={form.pickup_at} to={form.return_at} skip={order?.id} />
                </div>
              ))}
              {lines.length < usable.length && <div><button type="button" className="ghost small" onClick={() => setLines((rows) => [...rows, { rental_item_id: '', quantity: '1' }])}><Icon name="plus" size={14} /> Add another item</button></div>}
            </div>
          </fieldset>
          <label style={{ marginTop: 14 }}>Notes<textarea rows={2} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} placeholder="Delivery address, setup help, who collects" /></label>
          {(!order || order.status === 'quote') && (
            <label className="check"><input type="checkbox" checked={form.reserve} onChange={(e) => set('reserve', e.target.checked)} /> Reserve now, so nobody else can book these items for these dates</label>
          )}
          {error && <p className="error">{error}</p>}
          <div className="form-actions">
            <button disabled={busy} className="primary">{order ? 'Save' : form.reserve ? 'Reserve' : 'Save quote'}</button>
            <button type="button" onClick={onClose}>Cancel</button>
          </div>
        </form>
      )}
    </Modal>
  );
}

// ---------- Return ----------

function ReturnForm({ order, items, onClose, onSaved }: { order: any; items: any[]; onClose: () => void; onSaved: () => void }) {
  const [accounts, setAccounts] = useState<any[]>([]);
  const [form, setForm] = useState({ at: toLocalInput(new Date()), keep: '', reason: '', account: '' });
  const [error, setError] = useState('');
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));
  useEffect(() => {
    api.get('/api/accounting/accounts').then((list) => {
      const cash = (list || []).filter((row: any) => row.is_cash && row.is_active !== false);
      setAccounts(cash);
      if (cash[0]) setForm((current) => ({ ...current, account: current.account || cash[0].id }));
    }).catch(() => setAccounts([]));
  }, []);

  const back = form.at ? new Date(form.at) : new Date();
  const lateDays = back > new Date(order.return_at) ? Math.ceil((back.getTime() - new Date(order.return_at).getTime()) / 86400000) : 0;
  const lateFee = lateDays * (order.lines || []).reduce((sum: number, line: any) => sum + Number(items.find((row) => row.id === line.rental_item_id)?.late_fee_per_day || 0) * Number(line.quantity), 0);
  const deposit = order.deposit_invoice;
  const paid = Number(deposit?.amount_paid || 0);
  const keep = Number(form.keep || 0);
  const refund = Math.max(paid - keep, 0);

  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result = await rpc<any>('billing', 'return_rental', {
          p_order: order.id, p_at: fromLocalInput(form.at), p_refund_account: refund > 0 ? form.account || null : null, p_keep: keep, p_keep_reason: form.reason
        });
        const parts = [
          Number(result?.late_fee) ? `${money(result.late_fee)} late fee invoiced` : '',
          Number(result?.refunded) ? `${money(result.refunded)} deposit paid back` : '',
          Number(result?.kept) ? `${money(result.kept)} deposit kept` : ''
        ].filter(Boolean);
        toast.success(`${order.number} returned`, { detail: parts.join(' · ') || 'Everything is back. Nothing more to settle.' });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={`Return ${order.number}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Returned at<input type="datetime-local" required value={form.at} max={toLocalInput(new Date(Date.now() + 5 * 60000))} onChange={(e) => set('at', e.target.value)} /></label>
          {deposit && <label>Keep from the deposit<input type="number" min="0" max={Number(order.deposit_total)} step="0.01" placeholder="Nothing" value={form.keep} onChange={(e) => set('keep', e.target.value)} /></label>}
          {keep > 0 && <label style={{ gridColumn: '1 / -1' }}>Why is it kept?<input required maxLength={300} value={form.reason} onChange={(e) => set('reason', e.target.value)} placeholder="Cracked drip tray" /></label>}
          {deposit && refund > 0 && (
            <label style={{ gridColumn: '1 / -1' }}>Pay the deposit back from
              <select required value={form.account} onChange={(e) => set('account', e.target.value)}>
                <option value="">Choose an account</option>
                {accounts.map((row) => <option key={row.id} value={row.id}>{row.code ? `${row.code} · ` : ''}{row.name}</option>)}
              </select>
            </label>
          )}
        </div>
        <dl className={s.summary} style={{ marginTop: 14 }}>
          <div><dt>Due back</dt><dd>{when(order.return_at)}</dd></div>
          <div><dt>Late</dt><dd>{lateDays ? `${plural(lateDays, 'day')} · ${money(lateFee)} fee` : 'On time'}</dd></div>
          {deposit ? (
            <>
              <div><dt>Deposit paid</dt><dd>{money(paid)} of {money(deposit.amount)}</dd></div>
              <div className={s.total}><dt>Paid back</dt><dd>{money(refund)}</dd></div>
            </>
          ) : Number(order.deposit_total) > 0 ? (
            <div><dt>Deposit</dt><dd>Never invoiced, nothing to pay back</dd></div>
          ) : null}
        </dl>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button disabled={busy} className="primary">Mark returned</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// ---------- Rental drawer ----------

export function RentalDrawer({ orderId, items, canEdit, onClose, onChanged }: {
  orderId: string | null; items: any[]; canEdit: boolean; onClose: () => void; onChanged: () => void;
}) {
  const [order, setOrder] = useState<any>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<'' | 'edit' | 'return' | 'invoice' | 'cancel'>('');
  const { busy, run } = useSubmit();

  const load = async (id = orderId) => {
    if (!id) return;
    try {
      setOrder(await rpc('billing', 'get_rental', { p_order: id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    setOrder(null);
    setOpen('');
    load(orderId);
  }, [orderId]);

  const changed = async () => {
    await load();
    onChanged();
  };

  const act = (name: string, title: string, detail: string | ((result: any) => string)) => run(async () => {
    try {
      const result = await rpc('billing', name, { p_order: order.id });
      toast.success(title, { detail: typeof detail === 'function' ? detail(result) : detail });
      setOpen('');
      await changed();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  const status = order?.status;
  const invoiced = order?.invoice && order.invoice.status !== 'void';
  const footer = order && canEdit ? (
    <div className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'wrap' }}>
      {status === 'quote' && <button className="primary" disabled={busy} onClick={() => act('reserve_rental', 'Rental reserved', `${order.number} is held for ${order.customer_name}.`)}>Reserve</button>}
      {status === 'reserved' && <button className="primary" disabled={busy} onClick={() => act('pickup_rental', 'Picked up', `${order.customer_name} has it until ${when(order.return_at)}.`)}>Mark picked up</button>}
      {['picked_up', 'late'].includes(status) && <button className="primary" onClick={() => setOpen('return')}>Mark returned</button>}
      {['reserved', 'picked_up', 'late'].includes(status) && !invoiced && <button disabled={busy} onClick={() => setOpen('invoice')}><Icon name="invoice" size={14} /> Invoice</button>}
      {['quote', 'reserved'].includes(status) && !invoiced && <button onClick={() => setOpen('edit')}>Edit</button>}
      {['quote', 'reserved'].includes(status) && <button className="danger" disabled={busy} onClick={() => setOpen('cancel')}>Cancel rental</button>}
    </div>
  ) : undefined;

  return (
    <>
      {/* A form opened from the drawer hides it, so only one panel is ever on top; closing the form brings it back */}
      <Drawer open={!!orderId && open === ''} onClose={onClose} title={order ? `${order.number} · ${order.customer_name}` : 'Rental'}
        subtitle={order ? <RentalStatus status={order.status} /> : undefined} footer={footer}>
        {!order ? (error ? <p className="error">{error}</p> : <SkeletonText lines={6} />) : (
          <div className="stack">
            <dl className={s.summary}>
              <div><dt>Pickup</dt><dd>{when(order.pickup_at)}{order.picked_up_at ? ` · out ${when(order.picked_up_at)}` : ''}</dd></div>
              <div><dt>Return</dt><dd>{when(order.return_at)}{order.returned_at ? ` · back ${when(order.returned_at)}` : ''}</dd></div>
              {order.customer_phone && <div><dt>Phone</dt><dd><a href={`tel:${order.customer_phone}`}>{order.customer_phone}</a></dd></div>}
              {order.customer_email && <div><dt>Email</dt><dd style={{ overflowWrap: 'anywhere' }}>{order.customer_email}</dd></div>}
            </dl>

            <div className="table-wrap">
              <table>
                <thead><tr><th>Item</th><th className="num">Qty</th><th className="num">Price</th></tr></thead>
                <tbody>
                  {(order.lines || []).map((line: any) => (
                    <tr key={line.rental_item_id}>
                      <td className="wrap">{line.name}<div className={s.sub}>{plural(line.price_units, line.price_unit)} at {money(Number(line.unit_amount) / Math.max(1, Number(line.price_units)))}{Number(line.deposit) > 0 ? ` · ${money(line.deposit)} deposit` : ''}</div></td>
                      <td className="num">{line.quantity}</td>
                      <td className="num">{money(line.amount)}</td>
                    </tr>
                  ))}
                  <tr><td colSpan={2}><strong>Rental</strong></td><td className="num"><strong>{money(order.rental_total)}</strong></td></tr>
                  {Number(order.deposit_total) > 0 && <tr><td colSpan={2}>Refundable deposit</td><td className="num">{money(order.deposit_total)}</td></tr>}
                  {Number(order.late_fee) > 0 && <tr><td colSpan={2}>Late fee</td><td className="num">{money(order.late_fee)}</td></tr>}
                </tbody>
              </table>
            </div>

            {(order.invoice || order.deposit_invoice || order.late_invoice) && (
              <section className={s.section} style={{ marginTop: 0 }}>
                <h3>Invoices</h3>
                {[['Rental', order.invoice], ['Deposit', order.deposit_invoice], ['Late fee', order.late_invoice]].filter(([, row]) => row).map(([label, row]: any) => (
                  <div key={label} style={{ display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
                    <span>{label} · {row.invoice_number}</span>
                    <span style={{ display: 'inline-flex', gap: 8, alignItems: 'center' }}><InvoiceStatus status={row.status} /> {money(row.amount)}</span>
                  </div>
                ))}
              </section>
            )}

            {status === 'returned' && (Number(order.deposit_refunded) > 0 || Number(order.deposit_kept) > 0) && (
              <p className="muted" style={{ margin: 0 }}>
                {money(order.deposit_refunded)} deposit paid back{Number(order.deposit_kept) > 0 ? `, ${money(order.deposit_kept)} kept${order.keep_reason ? ` (${order.keep_reason})` : ''}` : ''}.
              </p>
            )}
            {status === 'late' && <p className="error" style={{ margin: 0 }}>This was due back {when(order.return_at)}. Late fees are added when it comes back.</p>}
            {order.notes && <p style={{ margin: 0, whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{order.notes}</p>}
          </div>
        )}
      </Drawer>

      {order && open === 'edit' && <RentalOrderForm order={order} items={items} onClose={() => setOpen('')} onSaved={changed} />}
      {order && open === 'return' && <ReturnForm order={order} items={items} onClose={() => setOpen('')} onSaved={changed} />}
      {order && open === 'invoice' && (
        <Modal title={`Invoice ${order.number}`} onClose={() => setOpen('')}>
          <p>This creates {Number(order.deposit_total) > 0 && !order.deposit_invoice ? 'two invoices' : 'an invoice'} for {order.customer_name} under Accounting:</p>
          <dl className={s.summary}>
            <div><dt>Rental</dt><dd>{money(order.rental_total)}</dd></div>
            {Number(order.deposit_total) > 0 && !order.deposit_invoice && <div><dt>Refundable deposit, due today</dt><dd>{money(order.deposit_total)}</dd></div>}
          </dl>
          <p className="muted small">Once invoiced, the dates and items can’t change unless you void the invoices.</p>
          <div className="form-actions">
            <button className="primary" disabled={busy} onClick={() => act('invoice_rental', 'Invoices created', `${order.number} for ${order.customer_name}. Find them under Accounting, Invoices.`)}>Create invoices</button>
            <button type="button" onClick={() => setOpen('')}>Cancel</button>
          </div>
        </Modal>
      )}
      {order && open === 'cancel' && (
        <Modal title={`Cancel ${order.number}?`} onClose={() => setOpen('')}>
          <p>The items are freed up for other bookings. The rental stays in the list as cancelled.</p>
          <div className="form-actions">
            <button className="danger" disabled={busy} onClick={() => act('cancel_rental', 'Rental cancelled', `${order.number} for ${order.customer_name}. The items are free again.`)}>Cancel rental</button>
            <button type="button" onClick={() => setOpen('')}>Keep it</button>
          </div>
        </Modal>
      )}
    </>
  );
}
