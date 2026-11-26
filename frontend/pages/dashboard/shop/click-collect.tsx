import { FormEvent, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { hoursText, prepText, slotLabel } from '@/components/ClickCollectPicker';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import ShopNav, { Attention, amount } from '@/components/ShopNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { rpc, rpcMaybe } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import shopCss from '@/styles/shop.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Click and collect (migration 855). Web shop orders with "Collect in store" land here:
// to pick -> ready (pickup code and ready message) -> collected (code checked) or not collected (cancel and restock, or more days).

export default function ShopClickCollect() {
  return <AppShell><ClickCollectApp /></AppShell>;
}

type Hours = Record<string, { open: string; close: string } | null>;
type Store = {
  id: string; location_id: string; location: string; name: string; address: string | null; phone: string | null; timezone: string;
  hours: Hours; prep_minutes: number; slot_minutes: number; slot_capacity: number | null; active: boolean; open_orders: number;
};
type CC = {
  id: string; order_id: string; number: number; customer_name: string; email: string | null; phone: string | null; total: number; currency: string;
  payment_method: string; paid: boolean; to_pay: number; order_status: string; store_id: string | null; store_name: string | null;
  slot_start: string | null; slot_end: string | null; status: 'to_pick' | 'ready' | 'collected' | 'not_collected'; pickup_code: string | null;
  token: string; wrong_codes: number; ready_at: string | null; hold_until: string | null; extended_times: number; due_at: string | null;
  overdue: boolean; message_sent_at: string | null; message_channels: string | null; collected_at: string | null; collected_by: string | null;
  collected_name: string | null; closed_at: string | null; closed_reason: string | null; created_at: string; note: string | null;
  items: { name: string; sku: string | null; quantity: number }[];
};
type Data = {
  can_manage: boolean;
  shop: { saved: boolean; enabled: boolean; slug: string | null; pickup_enabled: boolean; currency: string | null };
  settings: { saved: boolean; enabled: boolean; uncollected_days: number; send_email: boolean; send_sms: boolean; ready_note: string | null };
  stores: Store[]; locations: { id: string; name: string; is_main: boolean }[]; orders: CC[];
  people: { id: string; name: string }[];
};

const STATUS: Record<CC['status'], [string, string]> = {
  to_pick: ['pending', 'To pick'], ready: ['new', 'Ready'], collected: ['paid', 'Collected'], not_collected: ['cancelled', 'Not collected']
};
const DAY_NAMES = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
const SLOT_LENGTHS = [[0, 'No slots, collect any time'], [15, '15 minutes'], [30, '30 minutes'], [60, '1 hour'], [120, '2 hours'], [240, '4 hours']] as const;

const isToday = (v: string | null | undefined) => !!v && new Date(v).toDateString() === new Date().toDateString();
const when = (v: string | null | undefined) => (v ? new Date(v).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }) : '');
const digits = (v: string) => v.replace(/\D/g, '').slice(0, 6);

function ClickCollectApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'queue' | 'counter' | 'setup'>('queue');
  const [view, setView] = useState('today');
  const [store, setStore] = useState('');
  const [search, setSearch] = useState('');
  const [handing, setHanding] = useState<CC | null>(null);
  const [closing, setClosing] = useState<CC | null>(null);
  const [history, setHistory] = useState<CC | null>(null);
  const [editing, setEditing] = useState<Store | 'new' | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc('commerce', 'cc_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const act = (fn: string, params: Record<string, unknown>, ok: string) => run(async () => {
    try {
      const r = await rpc('commerce', fn, params);
      toast.success(ok, r?.message ? { detail: `Ready message: ${r.message}` } : undefined);
      load();
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Click and collect</h1>
        <p className="muted">Web shop orders that customers pick up in a store. Pick the items, mark the order ready to send the pickup code, and check the code when they come in.</p>
      </div>
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Click and collect didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={5} columns={5} /></div>;

  const inStore = data.orders.filter((o) => !store || o.store_id === store);
  const open = inStore.filter((o) => o.status === 'to_pick' || o.status === 'ready');
  const overdue = inStore.filter((o) => o.overdue);
  const toPick = inStore.filter((o) => o.status === 'to_pick');
  const ready = inStore.filter((o) => o.status === 'ready');
  const collectedToday = inStore.filter((o) => o.status === 'collected' && isToday(o.collected_at));
  const dueToday = open.filter((o) => isToday(o.slot_start) || !o.slot_start || (o.slot_start && new Date(o.slot_start) < new Date()));
  const q = search.trim().toLowerCase();
  const matches = (o: CC) => !q || (o.pickup_code || '').includes(q.replace(/\D/g, '') || '~') || o.customer_name?.toLowerCase().includes(q)
    || String(o.number) === q.replace(/^#/, '') || (o.phone || '').replace(/\D/g, '').includes(q.replace(/\D/g, '') || '~') || (o.email || '').toLowerCase().includes(q);
  const lists: Record<string, CC[]> = {
    today: [...dueToday, ...collectedToday.filter((o) => !dueToday.includes(o))],
    to_pick: toPick, ready, overdue,
    done: inStore.filter((o) => o.status === 'collected' || o.status === 'not_collected')
  };
  const shown = (lists[view] || []).filter(matches);
  const activeStores = data.stores.filter((st) => st.active);
  const setupMissing = !data.settings.saved || !activeStores.length;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <Segmented label="Section" value={tab} onChange={(v) => setTab(v as typeof tab)}
        options={[{ value: 'queue', label: 'Collections' }, { value: 'counter', label: 'Counter' }, { value: 'setup', label: 'Stores and settings' }]} />

      {tab !== 'setup' && (
        <>
          <Attention clear="Nothing is waiting too long." items={[
            setupMissing && { label: 'Set up your collection stores so shoppers can choose one at checkout', onClick: () => setTab('setup'), cta: 'Set up', tone: 'warn' },
            overdue.length > 0 && { label: `${overdue.length} ready ${overdue.length === 1 ? 'order has' : 'orders have'} not been collected after ${data.settings.uncollected_days} days`, onClick: () => { setTab('queue'); setView('overdue'); }, cta: 'Show', tone: 'danger' },
            toPick.length > 0 && { label: `${toPick.length} ${toPick.length === 1 ? 'order' : 'orders'} to pick`, onClick: () => { setTab('queue'); setView('to_pick'); }, cta: 'Show' }
          ]} />
          <div className="stats">
            <Stat label="To pick" value={toPick.length} tone={toPick.length ? 'warn' : 'good'} note={dueToday.filter((o) => o.status === 'to_pick').length ? `${dueToday.filter((o) => o.status === 'to_pick').length} due today` : 'Nothing due today'} />
            <Stat label="Ready to collect" value={ready.length} note={ready.length ? 'Waiting for the customer' : 'None waiting'} />
            <Stat label="Not collected in time" value={overdue.length} tone={overdue.length ? 'bad' : 'good'} note={`After ${data.settings.uncollected_days} days`} />
            <Stat label="Collected today" value={collectedToday.length} note={`${inStore.filter((o) => o.status === 'not_collected').length} not collected in 30 days`} />
          </div>
        </>
      )}

      {tab === 'queue' && (
        <section className="card">
          <div className={shopCss.filterBar}>
            {data.stores.length > 1 && (
              <select value={store} onChange={(e) => setStore(e.target.value)} aria-label="Store" style={{ maxWidth: 220 }}>
                <option value="">All stores</option>
                {data.stores.map((st) => <option key={st.id} value={st.id}>{st.name}</option>)}
              </select>
            )}
            <input type="search" value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Search by pickup code, name, order number or phone" aria-label="Search collections" />
          </div>
          <div className={shopCss.filterBar}>
            <Segmented label="Show" value={view} onChange={setView} options={[
              { value: 'today', label: `Today (${lists.today.length})` }, { value: 'to_pick', label: `To pick (${toPick.length})` },
              { value: 'ready', label: `Ready (${ready.length})` }, { value: 'overdue', label: `Overdue (${overdue.length})` },
              { value: 'done', label: `Done (${lists.done.length})` }
            ]} />
          </div>
          {data.orders.length === 0
            ? <EmptyState compact icon="inbox" title="No collection orders yet" line={setupMissing ? 'Add a store under Stores and settings. Shoppers then choose Collect in store at checkout.' : 'When a shopper chooses Collect in store, the order shows here.'}
                action={setupMissing && data.can_manage ? { label: 'Set up stores', onClick: () => setTab('setup') } : undefined} />
            : shown.length === 0
              ? <EmptyState compact icon="search" title={q ? 'No collections match your search' : 'Nothing here'} action={q ? { label: 'Clear search', onClick: () => setSearch('') } : undefined} />
              : (
                <div className={`table-wrap ${shopCss.hide4}`}>
                  <table>
                    <thead><tr><th>Order</th><th>Store and time</th><th>Items</th><th>Status</th><th>Message</th><th /></tr></thead>
                    <tbody>
                      {shown.map((o) => {
                        const [tone, label] = STATUS[o.status];
                        return (
                          <tr key={o.id}>
                            <td>#{o.number}<div className="muted small">{o.customer_name}{o.phone ? ` · ${o.phone}` : ''}</div>
                              <div className="small">{amount(o.total, o.currency)}{!o.paid && o.status !== 'not_collected' ? <span className="badge pending" style={{ marginLeft: 6 }}>To pay {amount(o.to_pay, o.currency)}</span> : ''}</div></td>
                            <td>{o.store_name || 'The shop'}<div className="muted small">{o.slot_start ? slotLabel(o.slot_start, o.slot_end) : `Ordered ${when(o.created_at)}`}</div></td>
                            <td>{o.items.map((i) => `${i.quantity} × ${i.name}`).join(', ')}</td>
                            <td><span className={`badge ${o.overdue ? 'cancelled' : tone}`}>{o.overdue ? 'Overdue' : label}</span>
                              {o.status === 'ready' && o.due_at && <div className="muted small">Hold until {when(o.due_at)}{o.extended_times ? ` (given more time ${o.extended_times}×)` : ''}</div>}
                              {o.status === 'collected' && <div className="muted small">{when(o.collected_at)}{o.collected_by ? ` by ${o.collected_by}` : ''}</div>}
                              {o.status === 'not_collected' && o.closed_reason && <div className="muted small">{o.closed_reason}</div>}
                              {o.wrong_codes > 0 && o.status === 'ready' && <div className="small error">{o.wrong_codes} wrong {o.wrong_codes === 1 ? 'code' : 'codes'} tried</div>}</td>
                            <td className="small">{o.message_sent_at ? `Sent by ${o.message_channels}` : o.status === 'ready' ? 'Not sent' : ''}</td>
                            <td style={{ whiteSpace: 'nowrap' }}>
                              {canEdit && o.status === 'to_pick' && <button type="button" className="small primary" disabled={busy} onClick={() => act('cc_mark_ready', { p_id: o.id }, `Order #${o.number} is ready`)}>Mark ready</button>}
                              {canEdit && o.status === 'ready' && <button type="button" className="small primary" onClick={() => setHanding({ ...o, pickup_code: null })}>Hand over</button>}
                              {canEdit && (o.status === 'ready' || o.status === 'to_pick') && <button type="button" className="small" onClick={() => setClosing(o)}>{o.status === 'ready' ? 'Not collected' : 'Cancel'}</button>}
                              {canEdit && o.status === 'ready' && <button type="button" className="small" disabled={busy} onClick={() => act('cc_resend', { p_id: o.id }, 'Ready message sent again')}>Resend</button>}
                              <button type="button" className="small" onClick={() => setHistory(o)}>History</button>
                              {data.can_manage && (o.status === 'collected' || o.status === 'not_collected') && (
                                <button type="button" className="small" disabled={busy} onClick={async () => { if ((await confirmDialog(`Remove collection record for order #${o.number}? The order stays in Orders.`))) act('cc_delete', { p_id: o.id }, 'Record removed'); }}>Remove</button>
                              )}
                            </td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                </div>
              )}
          <p className="muted small">An order takes its stock from the chosen store when it is placed. Cancelling a not collected order puts the stock back in that store.</p>
        </section>
      )}

      {tab === 'counter' && <Counter data={data} store={store} setStore={setStore} canEdit={canEdit} onHandOver={setHanding} />}
      {tab === 'setup' && <Setup data={data} onSaved={setData} onEdit={setEditing} reload={load} />}

      {handing && <HandOver order={handing} onClose={() => setHanding(null)} onDone={() => { setHanding(null); load(); }} />}
      {closing && <CloseOrder order={closing} days={data.settings.uncollected_days} onClose={() => setClosing(null)} onDone={() => { setClosing(null); load(); }} />}
      {history && <History order={history} onClose={() => setHistory(null)} />}
      {editing && <StoreForm store={editing === 'new' ? null : editing} data={data} onClose={() => setEditing(null)} onSaved={(d) => { setEditing(null); setData(d); }} />}
    </div>
  );
}

// Counter view: big code box for a phone or tablet at the till. A QR scanner that types the code works too.
function Counter({ data, store, setStore, canEdit, onHandOver }: { data: Data; store: string; setStore: (v: string) => void; canEdit: boolean; onHandOver: (o: CC) => void }) {
  const [code, setCode] = useState('');
  const [found, setFound] = useState<CC | null | undefined>(undefined);
  const [problem, setProblem] = useState('');
  const box = useRef<HTMLInputElement>(null);
  const { busy, run } = useSubmit();
  const waiting = data.orders.filter((o) => o.status === 'ready' && (!store || o.store_id === store));
  const find = (e?: FormEvent) => {
    e?.preventDefault();
    return run(async () => {
      setProblem('');
      if (code.length !== 6) { setProblem('A pickup code is 6 digits'); return; }
      try { setFound(await rpcMaybe('commerce', 'cc_find_code', { p_code: code })); } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <section className="card stack">
      {data.stores.length > 1 && (
        <label>Store<select value={store} onChange={(e) => setStore(e.target.value)}><option value="">All stores</option>{data.stores.map((st) => <option key={st.id} value={st.id}>{st.name}</option>)}</select></label>
      )}
      <form onSubmit={find} style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
        <input ref={box} inputMode="numeric" autoComplete="off" autoFocus value={code} placeholder="Pickup code" aria-label="Pickup code"
          onChange={(e) => { setCode(digits(e.target.value)); setFound(undefined); }}
          style={{ flex: '1 1 200px', fontSize: 28, letterSpacing: 6, textAlign: 'center', padding: '12px 10px', fontVariantNumeric: 'tabular-nums' }} />
        <button type="submit" className="primary" disabled={busy} style={{ minHeight: 52, minWidth: 120 }}>Find order</button>
      </form>
      {problem && <p className="error" style={{ margin: 0 }}>{problem}</p>}
      {found === null && <p className="error" style={{ margin: 0 }}>No ready order has that code. Check the number, or search by name under Collections.</p>}
      {found && (
        <div className="card" style={{ borderColor: 'var(--accent)' }}>
          <h3 style={{ margin: 0 }}>#{found.number} · {found.customer_name}</h3>
          <p className="muted small" style={{ margin: '4px 0' }}>{found.store_name || 'The shop'}{found.slot_start ? ` · ${slotLabel(found.slot_start, found.slot_end)}` : ''}</p>
          <ul style={{ margin: '8px 0', paddingLeft: 18 }}>{found.items.map((i, n) => <li key={n}>{i.quantity} × {i.name}{i.sku ? ` (${i.sku})` : ''}</li>)}</ul>
          <p style={{ margin: '0 0 8px' }}>{found.paid ? 'Paid' : <strong>To pay {amount(found.to_pay, found.currency)}</strong>}</p>
          {canEdit && <button type="button" className="primary" style={{ minHeight: 48, width: '100%' }} onClick={() => { onHandOver({ ...found, pickup_code: code }); setCode(''); setFound(undefined); }}>Hand over</button>}
        </div>
      )}
      <div>
        <h3 className="muted small" style={{ margin: '8px 0' }}>Waiting for collection ({waiting.length})</h3>
        {waiting.length === 0 ? <p className="muted small" style={{ margin: 0 }}>No ready orders{store ? ' at this store' : ''}.</p> : (
          <div className="stack" style={{ gap: 6 }}>
            {waiting.map((o) => (
              <button key={o.id} type="button" disabled={!canEdit} onClick={() => onHandOver({ ...o, pickup_code: null })}
                style={{ display: 'flex', justifyContent: 'space-between', gap: 8, textAlign: 'left', minHeight: 48 }}>
                <span>#{o.number} · {o.customer_name}<span className="muted small"> · {o.items.reduce((n, i) => n + i.quantity, 0)} items</span></span>
                <span>{o.overdue ? <span className="badge cancelled">Overdue</span> : o.paid ? <span className="badge paid">Paid</span> : <span className="badge pending">{amount(o.to_pay, o.currency)}</span>}</span>
              </button>
            ))}
          </div>
        )}
      </div>
    </section>
  );
}

function HandOver({ order, onClose, onDone }: { order: CC; onClose: () => void; onDone: () => void }) {
  // pickup_code is only prefilled when it came from the counter search; otherwise staff type what the customer shows
  const [code, setCode] = useState(order.pickup_code && order.pickup_code.length === 6 ? order.pickup_code : '');
  const [payment, setPayment] = useState('');
  const [name, setName] = useState('');
  const [problem, setProblem] = useState('');
  const [needsPay, setNeedsPay] = useState(!order.paid);
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        const r = await rpc('commerce', 'cc_collect', { p_id: order.id, p_code: code, p_payment: payment || null, p_collected_name: name || null });
        if (!r.ok) { setProblem(r.message); if (r.needs_payment) setNeedsPay(true); return; }
        toast.success(`Order #${order.number} collected`);
        onDone();
      } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={`Hand over order #${order.number}`} onClose={onClose}>
      <form onSubmit={submit} className="stack">
        <p style={{ margin: 0 }}>{order.customer_name} · {order.items.map((i) => `${i.quantity} × ${i.name}`).join(', ')}</p>
        <label>Pickup code from the customer
          <input inputMode="numeric" autoComplete="off" autoFocus required value={code} onChange={(e) => setCode(digits(e.target.value))}
            style={{ fontSize: 24, letterSpacing: 5, textAlign: 'center', fontVariantNumeric: 'tabular-nums' }} />
        </label>
        {needsPay && (
          <label>Payment of {amount(order.to_pay, order.currency)} taken by
            <select required value={payment} onChange={(e) => setPayment(e.target.value)}>
              <option value="">Choose</option><option value="cash">Cash</option><option value="card">Card</option><option value="bank">Bank transfer</option>
            </select>
          </label>
        )}
        <label>Collected by<input maxLength={120} value={name} onChange={(e) => setName(e.target.value)} placeholder="Optional, if someone else collects" /></label>
        {problem && <p className="error" style={{ margin: 0 }}>{problem}</p>}
        <div className="form-actions"><button type="submit" className="primary" disabled={busy || code.length !== 6}>{busy ? 'Checking…' : 'Check code and hand over'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function CloseOrder({ order, days, onClose, onDone }: { order: CC; days: number; onClose: () => void; onDone: () => void }) {
  const [action, setAction] = useState<'extend' | 'cancel'>(order.status === 'ready' ? 'extend' : 'cancel');
  const [more, setMore] = useState('3');
  const [reason, setReason] = useState('');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        await rpc('commerce', 'cc_uncollected', { p_id: order.id, p_action: action, p_days: action === 'extend' ? Number(more) : null, p_reason: reason || null });
        toast.success(action === 'extend' ? `Holding order #${order.number} for ${more} more days` : `Order #${order.number} cancelled and stock put back`);
        onDone();
      } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={`Order #${order.number} not collected`} onClose={onClose}>
      <form onSubmit={submit} className="stack">
        {order.status === 'ready' && <p className="muted" style={{ margin: 0 }}>Ready since {when(order.ready_at)}. Orders count as not collected after {days} days.</p>}
        {order.status === 'ready' && (
          <Segmented label="What to do" value={action} onChange={(v) => setAction(v as typeof action)}
            options={[{ value: 'extend', label: 'Give more time' }, { value: 'cancel', label: 'Cancel and restock' }]} />
        )}
        {action === 'extend'
          ? <label>More days<input type="number" min={1} max={30} required value={more} onChange={(e) => setMore(e.target.value)} /></label>
          : <p style={{ margin: 0 }}>This cancels the order, voids its invoice and puts the stock back{order.store_name ? ` in ${order.store_name}` : ''}. A paid order needs a refund from Orders instead.</p>}
        <label>Reason<input maxLength={300} value={reason} onChange={(e) => setReason(e.target.value)} placeholder={action === 'extend' ? 'Optional, for example customer called' : 'Optional, for example no reply after two reminders'} /></label>
        {problem && <p className="error" style={{ margin: 0 }}>{problem}</p>}
        <div className="form-actions"><button type="submit" className="primary" disabled={busy}>{action === 'extend' ? 'Give more time' : 'Cancel and restock'}</button><button type="button" onClick={onClose}>Back</button></div>
      </form>
    </Modal>
  );
}

function History({ order, onClose }: { order: CC; onClose: () => void }) {
  const [rows, setRows] = useState<{ kind: string; detail: string; by: string | null; at: string }[] | null>(null);
  useEffect(() => { rpc('commerce', 'cc_history', { p_id: order.id }).then(setRows).catch(() => setRows([])); }, [order.id]);
  return (
    <Modal title={`Order #${order.number} history`} onClose={onClose}>
      {!rows ? <p className="muted">Loading…</p> : rows.length === 0 ? <p className="muted">Nothing recorded yet.</p> : (
        <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
          {rows.map((r, n) => <li key={n}><strong>{when(r.at)}</strong> · {r.detail}{r.by ? <span className="muted"> · {r.by}</span> : ''}</li>)}
        </ul>
      )}
      <div className="form-actions"><button type="button" onClick={onClose}>Close</button></div>
    </Modal>
  );
}

function Setup({ data, onSaved, onEdit, reload }: { data: Data; onSaved: (d: Data) => void; onEdit: (s: Store | 'new') => void; reload: () => void }) {
  const [form, setForm] = useState({ ...data.settings, enabled: data.settings.saved ? data.settings.enabled : true, uncollected_days: String(data.settings.uncollected_days), ready_note: data.settings.ready_note || '' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const manage = data.can_manage;
  const save = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setProblem('');
      try { onSaved(await rpc('commerce', 'cc_save_settings', { p_data: form })); toast.success('Click and collect settings saved'); }
      catch (err: any) { setProblem(err.message); }
    });
  };
  const remove = (st: Store) => run(async () => {
    if (!(await confirmDialog(`Remove ${st.name} from click and collect?`))) return;
    try {
      const r = await rpc('commerce', 'cc_delete_store', { p_id: st.id });
      toast.success(r.result === 'deleted' ? 'Store removed' : 'Store switched off. Its past orders stay in the list.');
      reload();
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });
  return (
    <div className="stack">
      {!data.shop.saved && <p className="notice">Set up your web shop under Shop &gt; Settings first. Click and collect works on your web shop checkout.</p>}
      <section className="card">
        <h3 className={shopCss.title}>Settings</h3>
        <form onSubmit={save}>
          <fieldset disabled={!manage} style={{ border: 0, padding: 0, margin: 0 }}>
            <div className="form-grid">
              <label className={shopCss.inlineCheck} style={{ gridColumn: '1 / -1' }}><input type="checkbox" checked={form.enabled} onChange={(e) => setForm({ ...form, enabled: e.target.checked })} /> Let shoppers choose a store to collect from at checkout</label>
              <label>Not collected after (days)<input type="number" min={1} max={60} required value={form.uncollected_days} onChange={(e) => setForm({ ...form, uncollected_days: e.target.value })} /></label>
              <label className={shopCss.inlineCheck}><input type="checkbox" checked={form.send_email} onChange={(e) => setForm({ ...form, send_email: e.target.checked })} /> Email the ready message</label>
              <label className={shopCss.inlineCheck}><input type="checkbox" checked={form.send_sms} onChange={(e) => setForm({ ...form, send_sms: e.target.checked })} /> Text the ready message (uses your SMS connection)</label>
              <label style={{ gridColumn: '1 / -1' }}>Extra line in the ready message<textarea rows={2} maxLength={300} value={form.ready_note} onChange={(e) => setForm({ ...form, ready_note: e.target.value })} placeholder="Optional, for example bring photo ID" /></label>
            </div>
            <p className="muted small">Turning this on also turns on pickup for your web shop. Ready orders that pass the number of days show as overdue here, so you can give more time or cancel and restock.</p>
            {problem && <p className="error">{problem}</p>}
            {manage && <div className="form-actions"><button type="submit" className="primary" disabled={busy}>Save settings</button></div>}
          </fieldset>
          {!manage && <p className="muted small">Only managers can change these settings.</p>}
        </form>
      </section>
      <section className="card">
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
          <h3 className={shopCss.title} style={{ margin: 0 }}>Collection stores</h3>
          {manage && data.locations.length > 0 && <button type="button" className="primary" onClick={() => onEdit('new')}>Add a store</button>}
        </div>
        {data.stores.length === 0
          ? <EmptyState compact icon="inbox" title="No collection stores yet" line="Each store is one of your stock locations. Its stock is what shoppers can collect there." action={manage ? { label: 'Add a store', onClick: () => onEdit('new') } : undefined} />
          : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Store</th><th>Opening hours</th><th>Preparation and slots</th><th>Open orders</th><th /></tr></thead>
                <tbody>
                  {data.stores.map((st) => (
                    <tr key={st.id}>
                      <td>{st.name}{!st.active && <span className="badge cancelled" style={{ marginLeft: 6 }}>Off</span>}<div className="muted small">Stock from {st.location}{st.address ? ` · ${st.address}` : ''}</div></td>
                      <td className="small">{hoursText(st.hours) || 'Not set'}<div className="muted small">{st.timezone}</div></td>
                      <td className="small">{prepText(st.prep_minutes)}<div className="muted small">{st.slot_minutes ? `${st.slot_minutes} minute slots${st.slot_capacity ? `, up to ${st.slot_capacity} per slot` : ''}` : 'No slots'}</div></td>
                      <td>{st.open_orders}</td>
                      <td style={{ whiteSpace: 'nowrap' }}>{manage && <><button type="button" className="small" onClick={() => onEdit(st)}>Edit</button><button type="button" className="small" onClick={() => remove(st)}>Remove</button></>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
      </section>
    </div>
  );
}

function StoreForm({ store, data, onClose, onSaved }: { store: Store | null; data: Data; onClose: () => void; onSaved: (d: Data) => void }) {
  const zones = useMemo(() => {
    try { return (Intl as any).supportedValuesOf('timeZone') as string[]; } catch { return [] as string[]; }
  }, []);
  const browserZone = (() => { try { return Intl.DateTimeFormat().resolvedOptions().timeZone; } catch { return 'UTC'; } })();
  const used = new Set(data.stores.filter((st) => st.id !== store?.id).map((st) => st.location_id));
  const free = data.locations.filter((l) => !used.has(l.id));
  const defaultHours: Hours = Object.fromEntries([0, 1, 2, 3, 4, 5, 6].map((d) => [String(d), d === 0 ? null : { open: '09:00', close: '18:00' }]));
  const [form, setForm] = useState({
    location_id: store?.location_id || free[0]?.id || '', name: store?.name || '', address: store?.address || '', phone: store?.phone || '',
    timezone: store?.timezone || browserZone || 'UTC', prep_minutes: String(store?.prep_minutes ?? 120), slot_minutes: String(store?.slot_minutes ?? 60),
    slot_capacity: store?.slot_capacity ? String(store.slot_capacity) : '', active: store ? store.active : true
  });
  const [hours, setHours] = useState<Hours>(store ? { ...store.hours } : defaultHours);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const setDay = (d: number, patch: Partial<{ open: string; close: string }> | null) =>
    setHours((h) => ({ ...h, [String(d)]: patch === null ? null : { open: '09:00', close: '18:00', ...(h[String(d)] || {}), ...patch } }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setProblem('');
      const clean = Object.fromEntries(Object.entries(hours).filter(([, v]) => v));
      try { onSaved(await rpc('commerce', 'cc_save_store', { p_data: { ...form, id: store?.id || null, hours: clean } })); toast.success(store ? 'Store saved' : 'Store added'); }
      catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={store ? `Edit ${store.name}` : 'Add a collection store'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Stock location<select required value={form.location_id} onChange={(e) => setForm({ ...form, location_id: e.target.value })}>
            <option value="">Choose</option>{(store ? data.locations.filter((l) => !used.has(l.id)) : free).map((l) => <option key={l.id} value={l.id}>{l.name}</option>)}
          </select></label>
          <label>Name shoppers see<input maxLength={120} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} placeholder="Same as the location if empty" /></label>
          <label style={{ gridColumn: '1 / -1' }}>Address<input maxLength={300} value={form.address} onChange={(e) => setForm({ ...form, address: e.target.value })} placeholder="Shown at checkout and in the ready message" /></label>
          <label>Phone<input type="tel" maxLength={40} value={form.phone} onChange={(e) => setForm({ ...form, phone: e.target.value })} placeholder="Optional" /></label>
          <label>Time zone{zones.length
            ? <select value={form.timezone} onChange={(e) => setForm({ ...form, timezone: e.target.value })}>{(zones.includes(form.timezone) ? zones : [form.timezone, ...zones]).map((z) => <option key={z} value={z}>{z}</option>)}</select>
            : <input maxLength={64} value={form.timezone} onChange={(e) => setForm({ ...form, timezone: e.target.value })} />}</label>
          <label>Preparation time (minutes)<input type="number" min={0} max={20160} required value={form.prep_minutes} onChange={(e) => setForm({ ...form, prep_minutes: e.target.value })} /></label>
          <label>Collection slots<select value={form.slot_minutes} onChange={(e) => setForm({ ...form, slot_minutes: e.target.value })}>{SLOT_LENGTHS.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></label>
          {form.slot_minutes !== '0' && <label>Orders per slot<input type="number" min={1} max={1000} value={form.slot_capacity} onChange={(e) => setForm({ ...form, slot_capacity: e.target.value })} placeholder="No limit" /></label>}
          <label className={shopCss.inlineCheck}><input type="checkbox" checked={form.active} onChange={(e) => setForm({ ...form, active: e.target.checked })} /> Taking collection orders</label>
        </div>
        <h4>Opening hours</h4>
        <div className="stack" style={{ gap: 6 }}>
          {[1, 2, 3, 4, 5, 6, 0].map((d) => {
            const h = hours[String(d)];
            return (
              <div key={d} style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
                <label className={shopCss.inlineCheck} style={{ minWidth: 130 }}><input type="checkbox" checked={!!h} onChange={(e) => setDay(d, e.target.checked ? {} : null)} /> {DAY_NAMES[d]}</label>
                {h ? <>
                  <input type="time" value={h.open} onChange={(e) => setDay(d, { open: e.target.value })} aria-label={`${DAY_NAMES[d]} opens`} style={{ maxWidth: 130 }} />
                  <span className="muted">to</span>
                  <input type="time" value={h.close} onChange={(e) => setDay(d, { close: e.target.value })} aria-label={`${DAY_NAMES[d]} closes`} style={{ maxWidth: 130 }} />
                </> : <span className="muted small">Closed</span>}
              </div>
            );
          })}
        </div>
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save store'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
