import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { DrawerSection, Facts, PageHead, StatusPill } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Modal from '@/components/Modal';
import { call, ops, qty, useProcure } from '@/components/OpsKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/inventory.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Blanket purchase orders: an agreement with one supplier at fixed prices, called off as normal purchase orders

type Line = {
  id: string; line_no: number; item_id: string | null; sku: string | null; description: string; account_id: string | null; tax_rate_id: string | null;
  unit: string; agreed_price: number; total_qty: number | null; value_cap: number | null; min_qty: number | null;
  called_qty: number; called_value: number; received: number; remaining_qty: number | null; remaining_value: number | null; used_pct: number;
};
type Order = {
  id: string; number: string; title: string; vendor_id: string; vendor_name: string; start_date: string; end_date: string; days_left: number;
  currency: string; payment_terms: string; status: 'draft' | 'active' | 'expired' | 'closed'; notes: string; created_by: string | null;
  activated_by: string | null; activated_at: string | null; lines: Line[]; calloffs: any[];
};
type Data = {
  can_manage: boolean; can_edit: boolean; me: string; base_currency: string; orders: Order[]; people: { id: string; name: string }[];
  vendors: any[]; items: any[]; accounts: any[]; tax_rates: any[]; suggestions: any[];
};

const STATUS_LABEL: Record<string, string> = { draft: 'Draft', active: 'In force', expired: 'Expired', closed: 'Closed' };
const blankLine = { item_id: '', description: '', account_id: '', tax_rate_id: '', unit: '', agreed_price: '', total_qty: '', value_cap: '', min_qty: '' };
const n = (v: unknown) => Number(v || 0);

export default function BlanketOrders() {
  return <AppShell><BlanketApp /></AppShell>;
}

function BlanketApp() {
  const router = useRouter();
  const { data, error, reload } = useProcure<Data>('blanket_order_list');
  const [openId, setOpenId] = useState<string | null>(null);
  const [editing, setEditing] = useState<any>(null);
  const [calling, setCalling] = useState<{ order: Order; preset?: any } | null>(null);
  const [search, setSearch] = useState('');
  const [show, setShow] = useState<'all' | 'active' | 'draft' | 'ending' | 'ended'>('all');

  useEffect(() => {
    if (typeof router.query.open === 'string' && data) setOpenId(router.query.open);
  }, [router.query.open, data]);

  const orders = data?.orders || [];
  const ending = orders.filter((o) => o.status === 'active' && o.days_left <= 30);
  const nearCap = orders.filter((o) => o.status === 'active' && o.lines.some((l) => n(l.used_pct) >= 80));
  const drafts = orders.filter((o) => o.status === 'draft');
  const q = search.trim().toLowerCase();
  const shown = orders.filter((o) => (show === 'all' || (show === 'ending' ? ending.includes(o) : show === 'ended' ? ['expired', 'closed'].includes(o.status) : o.status === show))
    && (!q || `${o.number} ${o.vendor_name} ${o.title}`.toLowerCase().includes(q)));
  const open = orders.find((o) => o.id === openId) || null;
  const committed = orders.filter((o) => o.status === 'active').reduce((sum, o) => sum + o.lines.reduce((s, l) => s + n(l.called_value), 0), 0);
  const newOrder = () => setEditing({ vendor_id: '', title: '', start_date: today(), end_date: '', currency: data?.base_currency || '', payment_terms: '', notes: '', lines: [{ ...blankLine }] });

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Blanket orders" line="Agree prices and quantities with a supplier for a period, then call off what you need. Each call-off is a normal purchase order, so goods in, three-way match and bills work as usual.">
        {data?.can_edit && <button className="primary" onClick={newOrder}>New blanket order</button>}
      </PageHead>
      <InventoryNav />
      <ErrorNotice title="Could not load blanket orders" message={error} onRetry={reload} />
      <p className="sr-only" role="status" aria-live="polite">{data ? `${shown.length} ${shown.length === 1 ? 'agreement' : 'agreements'} shown` : 'Loading blanket orders'}</p>

      {data && orders.length > 0 && (
        <>
          <Attention clear="Nothing ends in the next 30 days and no line is near its limit." points={[
            ending.length > 0 && { label: `${ending.length} ${ending.length === 1 ? 'agreement ends' : 'agreements end'} in the next 30 days`, action: 'Show', onClick: () => setShow('ending') },
            nearCap.length > 0 && { label: `${nearCap.length} ${nearCap.length === 1 ? 'agreement has' : 'agreements have'} a line 80% or more used`, action: 'Open', onClick: () => setOpenId(nearCap[0].id) },
            data.can_manage && drafts.length > 0 && { label: `${drafts.length} ${drafts.length === 1 ? 'draft is' : 'drafts are'} waiting to be activated`, action: 'Show', onClick: () => setShow('draft') }
          ]} />
          <div className={styles.statRow}>
            <Stat label="In force" value={orders.filter((o) => o.status === 'active').length} note={`${orders.length} in all`} />
            <Stat label="Called off on agreements in force" value={money(committed)} note="At the agreed prices, before tax" />
            <Stat label="Ending within 30 days" value={ending.length} tone={ending.length ? 'warn' : 'good'} />
          </div>
        </>
      )}

      {data && data.suggestions.length > 0 && (
        <div className={ops.callout} role="note">
          <p><strong>Approved requests you can call off</strong></p>
          <ul>
            {data.suggestions.map((s) => {
              const order = orders.find((o) => o.id === s.order_id);
              return (
                <li key={s.request_id}>
                  {s.request} {s.title} is all on {s.order} with {s.vendor_name}.{' '}
                  {order && data.can_edit && <button type="button" className="link" onClick={() => setCalling({ order, preset: s })}>Call it off</button>}
                </li>
              );
            })}
          </ul>
        </div>
      )}

      {data && orders.length > 0 && (
        <div className={styles.toolbar}>
          <SearchBox value={search} onChange={setSearch} label="Search agreements" placeholder="Number, supplier or title" />
          <Segmented label="Show" value={show} onChange={setShow} options={[
            { value: 'all', label: `All ${orders.length}` },
            { value: 'active', label: `In force ${orders.filter((o) => o.status === 'active').length}` },
            { value: 'ending', label: `Ending soon ${ending.length}` },
            { value: 'draft', label: `Draft ${drafts.length}` },
            { value: 'ended', label: 'Ended' }
          ]} />
        </div>
      )}

      {!data ? <SkeletonTable rows={4} columns={6} /> : orders.length === 0 ? (
        <div className="card">
          <EmptyState icon="quote" title="No blanket orders yet" line="Set one up when you buy the same things from a supplier again and again at an agreed price."
            action={data.can_edit ? { label: 'New blanket order', onClick: newOrder } : undefined} />
        </div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="No agreements match" line="Try another search or filter." action={{ label: 'Clear filters', onClick: () => { setSearch(''); setShow('all'); } }} /></div>
      ) : (
        <div className={`card table-wrap ${ops.clickRow}`}>
          <table>
            <thead>
              <tr><th>Agreement</th><th>Supplier</th><th className={styles.hideSm}>Period</th><th>Status</th><th className="num">Used</th><th className={`num ${styles.hideMd}`}>Call-offs</th></tr>
            </thead>
            <tbody>
              {shown.map((o) => {
                const used = Math.max(0, ...o.lines.map((l) => n(l.used_pct)));
                return (
                  <tr key={o.id} tabIndex={0} aria-label={`Open ${o.number}`} onClick={() => setOpenId(o.id)}
                    onKeyDown={(e) => { if ((e.key === 'Enter' || e.key === ' ') && e.target === e.currentTarget) { e.preventDefault(); setOpenId(o.id); } }}>
                    <td className="wrap"><span className={ops.title}>{o.number}</span>{o.title && <span className={ops.sub}>{o.title}</span>}</td>
                    <td className="wrap">{o.vendor_name}</td>
                    <td className={styles.hideSm}>{formatDate(o.start_date)} to {formatDate(o.end_date)}
                      {o.status === 'active' && o.days_left <= 30 && <span className={`${ops.sub} ${ops.bad}`}>{o.days_left === 0 ? 'Ends today' : `Ends in ${o.days_left} ${o.days_left === 1 ? 'day' : 'days'}`}</span>}
                    </td>
                    <td><StatusPill status={o.status} label={STATUS_LABEL[o.status]} /></td>
                    <td className="num"><UsedMeter value={used} /></td>
                    <td className={`num ${styles.hideMd}`}>{o.calloffs.length}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      {data && (
        <OrderDrawer order={open} data={data} onClose={() => { setOpenId(null); if (router.query.open) router.replace(router.pathname, undefined, { shallow: true }); }}
          onEdit={(o) => setEditing({ ...o, lines: o.lines.map((l) => ({ ...l, item_id: l.item_id || '', account_id: l.account_id || '', tax_rate_id: l.tax_rate_id || '',
            agreed_price: String(l.agreed_price), total_qty: l.total_qty ?? '', value_cap: l.value_cap ?? '', min_qty: l.min_qty ?? '' })) })}
          onCallOff={(o) => setCalling({ order: o })} onChanged={reload} />
      )}
      {editing && data && (
        <AgreementForm initial={editing} data={data} onClose={() => setEditing(null)}
          onSaved={async (id) => { setEditing(null); await reload(); setOpenId(id); }} />
      )}
      {calling && data && (
        <CallOffForm order={calling.order} preset={calling.preset} base={data.base_currency} onClose={() => setCalling(null)}
          onDone={async (result) => {
            setCalling(null);
            await reload();
            const warn = (result.warnings || []) as any[];
            toast.success(`${result.po_number} made`, {
              detail: warn.length ? `Approved on the agreement. ${warn.map((w) => `${w.description} is ${w.used_pct}% used`).join('. ')}.` : 'Approved on the agreement, ready for goods in.',
              action: { label: 'Receive goods', onClick: () => router.push('/dashboard/inventory/receiving') }
            });
          }} />
      )}
    </div>
  );
}

function UsedMeter({ value }: { value: number }) {
  const tone = value >= 100 ? ops.danger : value >= 80 ? ops.warn : '';
  return (
    <span className={ops.meter}>
      {qty(value)}%
      <span className={ops.meterTrack}><span className={tone} style={{ width: `${Math.max(4, Math.min(100, value))}%` }} /></span>
    </span>
  );
}

function OrderDrawer({ order, data, onClose, onEdit, onCallOff, onChanged }: {
  order: Order | null; data: Data; onClose: () => void; onEdit: (o: Order) => void; onCallOff: (o: Order) => void; onChanged: () => Promise<void>;
}) {
  const { busy, run } = useSubmit();
  const [error, setError] = useState('');
  useEffect(() => setError(''), [order?.id]);
  const person = (id: string | null) => data.people.find((p) => p.id === id)?.name || '—';
  const act = (fn: () => Promise<unknown>, title: string, detail?: string) => run(async () => {
    try {
      await fn();
      await onChanged();
      toast.success(title, { detail });
    } catch (err: any) {
      setError(err.message);
    }
  });
  const o = order;
  const mine = o?.created_by === data.me;

  return (
    <Drawer open={!!o} title={o?.number || ''} subtitle={o ? `${o.vendor_name}${o.title ? ` · ${o.title}` : ''}` : ''} onClose={onClose} width={640}
      footer={o && (
        <div className="row-actions">
          {o.status === 'active' && data.can_edit && <button className="primary" disabled={busy} onClick={() => onCallOff(o)}>Call off</button>}
          {o.status === 'draft' && data.can_manage && (
            <button className="primary" disabled={busy} onClick={() => act(() => call('set_blanket_status', { p_id: o.id, p_status: 'active' }), 'Agreement in force', `${o.number} can be called off now`)}>Activate</button>
          )}
          {((o.status === 'draft' && data.can_edit) || (['active', 'expired'].includes(o.status) && data.can_manage)) && <button disabled={busy} onClick={() => onEdit(o)}>Edit</button>}
          {['active', 'expired'].includes(o.status) && data.can_manage && (
            <button disabled={busy} onClick={async () => (await confirmDialog(`Close ${o.number}? No more call-offs can be made on it.`)) && act(() => call('set_blanket_status', { p_id: o.id, p_status: 'closed' }), 'Agreement closed')}>Close</button>
          )}
          {o.calloffs.length === 0 && (data.can_manage || (o.status === 'draft' && mine)) && (
            <button className="danger" disabled={busy} onClick={async () => (await confirmDialog(`Delete ${o.number}? This can't be undone.`)) && act(() => call('delete_blanket_order', { p_id: o.id }), 'Agreement deleted').then(onClose)}>Delete</button>
          )}
        </div>
      )}>
      {o && (
        <div className="stack">
          <ErrorNotice message={error} />
          {o.status === 'draft' && (
            <p className="muted small">
              {data.can_manage ? (mine ? 'Another owner or admin activates it, because call-offs are approved on the agreement.' : 'Check the prices and limits, then activate it. Call-offs are approved on it from then on.')
                : 'An owner or admin activates it. Call-offs are approved on the agreement from then on.'}
            </p>
          )}
          {o.status === 'active' && o.days_left <= 30 && <p className={ops.bad}>{o.days_left === 0 ? 'It ends today.' : `It ends in ${o.days_left} ${o.days_left === 1 ? 'day' : 'days'}.`} Agree a renewal in time.</p>}
          <Facts items={[
            ['Status', <StatusPill key="s" status={o.status} label={STATUS_LABEL[o.status]} />],
            ['Period', `${formatDate(o.start_date)} to ${formatDate(o.end_date)}`],
            ['Currency', o.currency], ['Payment terms', o.payment_terms || '—'],
            ['Set up by', person(o.created_by)], ['Activated by', o.activated_by ? `${person(o.activated_by)}, ${formatDate(o.activated_at)}` : '—'],
            ['Notes', o.notes || '—']
          ]} />
          <DrawerSection title="Lines">
            <div className="table-wrap">
              <table>
                <thead><tr><th>Item</th><th className="num">Price</th><th className="num">Called off</th><th className={`num ${styles.hideSm}`}>Received</th><th className="num">Left</th><th className="num">Used</th></tr></thead>
                <tbody>
                  {o.lines.map((l) => (
                    <tr key={l.id}>
                      <td className="wrap"><span className={ops.title}>{l.description}</span>
                        <span className={ops.sub}>{[l.sku, l.total_qty ? `${qty(l.total_qty)} ${l.unit}`.trim() : null, l.value_cap ? `cap ${money(l.value_cap, o.currency)}` : null, l.min_qty ? `min ${qty(l.min_qty)}` : null].filter(Boolean).join(' · ')}</span>
                      </td>
                      <td className="num">{money(l.agreed_price, o.currency)}</td>
                      <td className="num">{qty(l.called_qty)}<span className={ops.sub}>{money(l.called_value, o.currency)}</span></td>
                      <td className={`num ${styles.hideSm}`}>{qty(l.received)}</td>
                      <td className="num">{l.remaining_qty !== null ? qty(l.remaining_qty) : '—'}{l.remaining_value !== null && <span className={ops.sub}>{money(l.remaining_value, o.currency)}</span>}</td>
                      <td className="num"><UsedMeter value={n(l.used_pct)} /></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <p className="muted small">Received is what arrived less what was rejected at goods in.</p>
          </DrawerSection>
          <DrawerSection title={`Call-offs (${o.calloffs.length})`}>
            {o.calloffs.length === 0 ? <p className="muted">None yet.</p> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Order</th><th>Date</th><th>Status</th><th className="num">Amount</th></tr></thead>
                  <tbody>
                    {o.calloffs.map((c) => (
                      <tr key={c.id}>
                        <td><Link href="/dashboard/accounting/purchase-orders">{c.po_number}</Link>{c.request && <span className={ops.sub}>For {c.request}</span>}</td>
                        <td>{formatDate(c.order_date)}{c.expected_date && <span className={ops.sub}>Expected {formatDate(c.expected_date)}</span>}</td>
                        <td><StatusPill status={c.po_status} /></td>
                        <td className="num">{money(c.amount, o.currency)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </DrawerSection>
        </div>
      )}
    </Drawer>
  );
}

function AgreementForm({ initial, data, onClose, onSaved }: { initial: any; data: Data; onClose: () => void; onSaved: (id: string) => void }) {
  const [form, setForm] = useState<any>(initial);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const locked = Boolean(form.id) && form.status !== 'draft';
  const set = (field: string, value: unknown) => setForm((f: any) => ({ ...f, [field]: value }));
  const setLine = (index: number, patch: any) => setForm((f: any) => ({ ...f, lines: f.lines.map((l: any, i: number) => (i === index ? { ...l, ...patch } : l)) }));
  const pickItem = (index: number, id: string) => {
    const item = data.items.find((i) => i.id === id);
    setLine(index, { item_id: id, description: item ? item.name : '', unit: item?.unit || '', account_id: '' });
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const id = await call<string>('save_blanket_order', { p_id: form.id || null, p_data: {
          vendor_id: form.vendor_id, title: form.title, start_date: form.start_date, end_date: form.end_date, currency: form.currency,
          payment_terms: form.payment_terms, notes: form.notes,
          lines: form.lines.map((l: any) => ({ item_id: l.item_id || null, description: l.description, account_id: l.account_id || null, tax_rate_id: l.tax_rate_id || null,
            unit: l.unit, agreed_price: String(l.agreed_price ?? ''), total_qty: String(l.total_qty ?? ''), value_cap: String(l.value_cap ?? ''), min_qty: String(l.min_qty ?? '') }))
        } });
        toast.success(form.id ? 'Agreement saved' : 'Draft agreement saved', { detail: form.id ? undefined : 'An owner or admin activates it before call-offs' });
        onSaved(id);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={form.id ? `Edit ${form.number}` : 'New blanket order'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Supplier
            <select required disabled={locked} value={form.vendor_id} onChange={(e) => set('vendor_id', e.target.value)}>
              <option value="">Choose a supplier</option>
              {data.vendors.filter((v) => v.is_active || v.id === form.vendor_id).map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
            </select>
          </label>
          <label>Title<input maxLength={120} placeholder="e.g. Coffee beans 2027" value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
          <label>Starts<input required type="date" value={form.start_date} onChange={(e) => set('start_date', e.target.value)} /></label>
          <label>Ends<input required type="date" min={form.start_date || undefined} value={form.end_date} onChange={(e) => set('end_date', e.target.value)} /></label>
          <label>Currency<input maxLength={3} disabled={locked} placeholder={data.base_currency} value={form.currency} onChange={(e) => set('currency', e.target.value.toUpperCase())} /></label>
          <label>Payment terms<input maxLength={120} placeholder="e.g. 30 days from invoice" value={form.payment_terms} onChange={(e) => set('payment_terms', e.target.value)} /></label>
        </div>

        {locked ? (
          <p className="muted small">The agreement is in force, so prices and limits stay as agreed. You can move the dates and change the terms. To change a price, close it and set up a new one.</p>
        ) : (
          <div className="stack" style={{ margin: 'var(--s-3) 0' }}>
            <strong>Lines</strong>
            {form.lines.map((line: any, index: number) => (
              <fieldset key={index} className="card" style={{ padding: 'var(--s-3)', margin: 0 }}>
                <legend className="sr-only">Line {index + 1}</legend>
                <div className="form-grid">
                  <label>Item
                    <select value={line.item_id} onChange={(e) => pickItem(index, e.target.value)}>
                      <option value="">Something else (not a stock item)</option>
                      {data.items.map((item) => <option key={item.id} value={item.id}>{item.name}{item.sku ? ` (${item.sku})` : ''}</option>)}
                    </select>
                  </label>
                  {!line.item_id && <label>Description<input required maxLength={200} placeholder="e.g. Monthly cleaning visit" value={line.description} onChange={(e) => setLine(index, { description: e.target.value })} /></label>}
                  {!line.item_id && (
                    <label>Account
                      <select required value={line.account_id} onChange={(e) => setLine(index, { account_id: e.target.value })}>
                        <option value="">Choose an account</option>
                        {data.accounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
                      </select>
                    </label>
                  )}
                  <label>Unit<input maxLength={20} placeholder="e.g. box" value={line.unit} onChange={(e) => setLine(index, { unit: e.target.value })} /></label>
                  <label>Agreed price each<input required type="number" min="0" step="0.0001" value={line.agreed_price} onChange={(e) => setLine(index, { agreed_price: e.target.value })} /></label>
                  <label>Tax
                    <select value={line.tax_rate_id} onChange={(e) => setLine(index, { tax_rate_id: e.target.value })}>
                      <option value="">No tax</option>
                      {data.tax_rates.filter((t) => t.is_active || t.id === line.tax_rate_id).map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
                    </select>
                  </label>
                  <label>Total quantity<input type="number" min="0" step={line.item_id ? '1' : '0.01'} placeholder="No limit" value={line.total_qty} onChange={(e) => setLine(index, { total_qty: e.target.value })} /></label>
                  <label>Value cap ({form.currency || data.base_currency})<input type="number" min="0" step="0.01" placeholder="No cap" value={line.value_cap} onChange={(e) => setLine(index, { value_cap: e.target.value })} /></label>
                  <label>Minimum call-off<input type="number" min="0" step={line.item_id ? '1' : '0.01'} placeholder="None" value={line.min_qty} onChange={(e) => setLine(index, { min_qty: e.target.value })} /></label>
                </div>
                <div className={ops.spread} style={{ marginTop: 8 }}>
                  <span className="muted small">{line.item_id ? 'Stock item, booked to 1400 Inventory when received.' : 'Set a total quantity, a value cap or both.'}</span>
                  <button type="button" className="small ghost" disabled={form.lines.length === 1} onClick={() => set('lines', form.lines.filter((_: any, i: number) => i !== index))}>Remove line</button>
                </div>
              </fieldset>
            ))}
            <div><button type="button" className="link" onClick={() => set('lines', [...form.lines, { ...blankLine }])}>+ Add a line</button></div>
          </div>
        )}
        <label>Notes<textarea rows={2} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} placeholder="Delivery terms, contacts, price review dates" /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function CallOffForm({ order, preset, base, onClose, onDone }: { order: Order; preset?: any; base: string; onClose: () => void; onDone: (result: any) => void }) {
  const [amounts, setAmounts] = useState<Record<string, string>>(() => {
    const start: Record<string, string> = {};
    (preset?.lines || []).forEach((l: any) => { if (l.line_id) start[l.line_id] = String(n(start[l.line_id]) + n(l.quantity)); });
    return start;
  });
  const [expected, setExpected] = useState(preset?.needed_by && preset.needed_by >= today() ? preset.needed_by : '');
  const [rate, setRate] = useState('');
  const [notes, setNotes] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const foreign = order.currency !== base;

  const rows = order.lines.map((l) => {
    const q = n(amounts[l.id]);
    const value = Math.round(q * n(l.agreed_price) * 100) / 100;
    const afterQty = n(l.called_qty) + q;
    const afterValue = n(l.called_value) + value;
    const used = Math.max(l.total_qty ? (afterQty / n(l.total_qty)) * 100 : 0, l.value_cap ? (afterValue / n(l.value_cap)) * 100 : 0);
    const problem = q <= 0 ? '' : l.item_id && q % 1 !== 0 ? 'Whole numbers only'
      : l.min_qty && q < n(l.min_qty) ? `At least ${qty(l.min_qty)}`
      : l.total_qty && afterQty > n(l.total_qty) ? `Only ${qty(l.remaining_qty)} left`
      : l.value_cap && afterValue > n(l.value_cap) ? `Only ${money(l.remaining_value, order.currency)} left` : '';
    return { l, q, value, used, problem };
  });
  const total = rows.reduce((s, r) => s + r.value, 0);
  const blocked = rows.some((r) => r.problem) || !rows.some((r) => r.q > 0);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        onDone(await call('create_calloff', { p_id: order.id, p_data: {
          lines: rows.filter((r) => r.q > 0).map((r) => ({ line_id: r.l.id, quantity: String(r.q) })),
          expected_date: expected || null, exchange_rate: foreign ? rate : null, notes, request_id: preset?.request_id || null
        } }));
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={`Call off ${order.number}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted small">
          {order.vendor_name}, at the agreed prices. The purchase order is approved on the agreement{preset ? ` and ${preset.request} is marked as ordered` : ''}.
          Agreement ends {formatDate(order.end_date)}.
        </p>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Item</th><th className="num">Left</th><th className="num">Quantity</th><th className="num">Amount</th></tr></thead>
            <tbody>
              {rows.map(({ l, q, value, used, problem }) => (
                <tr key={l.id}>
                  <td className="wrap"><span className={ops.title}>{l.description}</span><span className={ops.sub}>{money(l.agreed_price, order.currency)} each{l.min_qty ? ` · min ${qty(l.min_qty)}` : ''}</span></td>
                  <td className="num">{l.remaining_qty !== null ? qty(l.remaining_qty) : '—'}{l.remaining_value !== null && <span className={ops.sub}>{money(l.remaining_value, order.currency)}</span>}</td>
                  <td className="num">
                    <input className={ops.pickInput} aria-label={`Quantity of ${l.description}`} aria-invalid={Boolean(problem)} type="number" min="0" step={l.item_id ? '1' : '0.01'}
                      value={amounts[l.id] || ''} onChange={(e) => setAmounts({ ...amounts, [l.id]: e.target.value })} />
                    {problem ? <span className={`${ops.sub} ${ops.bad}`}>{problem}</span>
                      : q > 0 && used >= 80 ? <span className={`${ops.sub} ${ops.bad}`}>{Math.round(used)}% used after this</span> : null}
                  </td>
                  <td className="num">{q > 0 ? money(value, order.currency) : '—'}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <div className={ops.spread} style={{ margin: 'var(--s-3) 0' }}>
          <span className="muted">Total before tax</span>
          <strong style={{ fontSize: 'var(--text-lg)' }}>{money(total, order.currency)}</strong>
        </div>
        <div className="form-grid">
          <label>Expected by<input type="date" min={today()} value={expected} onChange={(e) => setExpected(e.target.value)} /></label>
          {foreign && <label>Exchange rate ({order.currency} to {base})<input required type="number" min="0.000001" step="any" value={rate} onChange={(e) => setRate(e.target.value)} /></label>}
        </div>
        <label>Notes<input maxLength={500} placeholder="Delivery instructions" value={notes} onChange={(e) => setNotes(e.target.value)} /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || blocked}>Make the purchase order</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
