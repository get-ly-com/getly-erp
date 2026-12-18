import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import ErrorNotice from '@/components/ErrorNotice';
import ShopNav, { Attention, amount, cents, printReceipt } from '@/components/ShopNav';
import { orderWithFbr } from '@/lib/fbr/client';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { newSaleId } from '@/lib/offlineSales';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/restaurant.module.css';
import TipPicker, { NO_TIP, TipValue } from '@/components/TipPicker';
import { DEFAULT_TIP_SETTINGS, TipSettings, normaliseSettings, tipBase } from '@/lib/tips';
import { courseOptions, heldCourses, mergeTargets, moveTargets, seatOptions, sendableNow } from '@/lib/posTabs';

export default function ShopFloor() {
  return <AppShell><FloorApp /></AppShell>;
}

const STATUS: Record<string, string> = { free: 'Free', open: 'Occupied', bill: 'Bill requested' };
const KITCHEN: Record<string, [string, string]> = {
  pending: ['', 'Not sent'], new: ['new', 'Sent'], cooking: ['pending', 'Cooking'], ready: ['paid', 'Ready'], served: ['delivered', 'Served']
};

function FloorApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [area, setArea] = useState<string>('');
  const [tab, setTab] = useState<any>(null);
  const [setup, setSetup] = useState<'area' | 'table' | 'takeaway' | null>(null);
  const { run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const fresh = await rpc('commerce', 'floor_data');
      setData(fresh);
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); const t = window.setInterval(load, 20000); return () => window.clearInterval(t); }, [load]);
  useEffect(() => { if (data && !area && data.areas[0]) setArea(data.areas[0].id); }, [data, area]);

  const openTable = (table: any) => run(async () => {
    try {
      const opened = table.tab_id ? await rpc('commerce', 'get_tab', { p_tab: table.tab_id }) : canEdit ? await rpc('commerce', 'open_tab', { p_table: table.id, p_label: null, p_guests: null }) : null;
      if (opened) setTab(opened);
      load();
    } catch (err: any) { toast.error('That table didn’t open', { detail: err.message }); }
  });
  const openOther = (id: string) => run(async () => {
    try { setTab(await rpc('commerce', 'get_tab', { p_tab: id })); } catch (err: any) { toast.error('That order didn’t open', { detail: err.message }); }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Tables</h1>
        <p className="muted">Tap a table to open its bill, add dishes and send them to the kitchen. Bills are paid through the register, so sales, tax and the cash drawer stay in one place.</p>
      </div>
      <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
        <Link href="/dashboard/shop/kitchen" className="button">Kitchen screen</Link>
        {canEdit && <button type="button" onClick={() => setSetup('takeaway')}>New takeaway</button>}
        {canEdit && <button type="button" className="primary" onClick={() => setSetup(data?.areas?.length ? 'table' : 'area')}>{data?.areas?.length ? 'Add a table' : 'Add an area'}</button>}
      </div>
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="The floor plan didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={4} columns={4} /></div>;

  const current = data.areas.find((a: any) => a.id === area) || data.areas[0];
  const counts = data.areas.flatMap((a: any) => a.tables).reduce((acc: any, t: any) => ({ ...acc, [t.status]: (acc[t.status] || 0) + 1 }), {});

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <Attention clear="No table is waiting on its bill or on food that is ready." items={[
        (counts.bill || 0) > 0 && { label: `${counts.bill} ${counts.bill === 1 ? 'table wants' : 'tables want'} the bill`, tone: 'danger' },
        (() => { const n = data.areas.flatMap((a: any) => a.tables).filter((t: any) => t.ready > 0).length; return n > 0 && { label: `Food is ready for ${n} ${n === 1 ? 'table' : 'tables'}`, tone: 'warn' as const, href: '/dashboard/shop/kitchen', cta: 'Kitchen' }; })(),
        !data.shift_open && { label: 'The till is closed, open it before taking payment', href: '/dashboard/shop/register', cta: 'Open', tone: 'warn' }
      ]} />
      {!data.shift_open && <p className="notice">The till is closed. You can take orders, but open the till in <Link href="/dashboard/shop/register">Register</Link> before taking payment.</p>}

      {data.areas.length === 0
        ? <div className="card"><EmptyState title="Set up your floor" line="Add an area, like Inside or Patio, then add its tables." action={canEdit ? { label: 'Add an area', onClick: () => setSetup('area') } : undefined} /></div>
        : (
          <section className="card">
            <div className={s.areas}>
              {data.areas.map((a: any) => (
                <button key={a.id} type="button" aria-pressed={a.id === current?.id} className={a.id === current?.id ? 'primary' : ''} onClick={() => setArea(a.id)}>{a.name} <span className="muted small">{a.tables.length}</span></button>
              ))}
              {canEdit && <button type="button" className="small" onClick={() => setSetup('area')}>+ Area</button>}
            </div>
            <div className={s.legend} style={{ marginBottom: 12 }}>
              <span><i className={s.dot} />Free {counts.free || 0}</span>
              <span><i className={`${s.dot} ${s.dotOpen}`} />Occupied {counts.open || 0}</span>
              <span><i className={`${s.dot} ${s.dotBill}`} />Bill requested {counts.bill || 0}</span>
            </div>
            {current?.tables.length === 0
              ? <EmptyState compact title="No tables here yet" line="Add the tables in this area." action={canEdit ? { label: 'Add a table', onClick: () => setSetup('table') } : undefined} />
              : (
                <div className={s.floor}>
                  {current?.tables.map((t: any) => (
                    <button key={t.id} type="button" className={`${s.table} ${s[t.status] || ''}`} onClick={() => openTable(t)} aria-label={`Table ${t.name}, ${STATUS[t.status]}`}>
                      <strong>{t.name}</strong>
                      <small>{STATUS[t.status]}{t.guests ? ` · ${t.guests} guests` : ` · ${t.seats} seats`}</small>
                      {t.status !== 'free' && <span className={s.num}>{amount(t.total, data.currency)}</span>}
                      {t.ready > 0 && <span className="badge paid">{t.ready} ready</span>}
                      {t.opened_at && <small>Since {new Date(t.opened_at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}</small>}
                    </button>
                  ))}
                </div>
              )}
          </section>
        )}

      {data.other_tabs.length > 0 && (
        <section className="card">
          <h3 style={{ marginTop: 0 }}>Takeaway and delivery</h3>
          <div className={s.floor}>
            {data.other_tabs.map((t: any) => (
              <button key={t.id} type="button" className={`${s.table} ${s[t.status] || ''}`} onClick={() => openOther(t.id)}>
                <strong style={{ fontSize: 15 }}>{t.label}</strong>
                <small>{t.source === 'delivery' ? 'Delivery' : 'Takeaway'} · {STATUS[t.status]}</small>
              </button>
            ))}
          </div>
        </section>
      )}

      {setup && <Setup kind={setup} areas={data.areas} area={current?.id} onClose={() => setSetup(null)} onDone={(opened) => { setSetup(null); if (opened) setTab(opened); load(); }} />}
      {tab && <TabPanel tab={tab} menu={data.menu} currency={data.currency} canEdit={canEdit} shiftOpen={data.shift_open} moveTo={moveTargets(data.areas)} mergeWith={mergeTargets(data.areas, data.other_tabs, tab.id)} onChange={(t) => { setTab(t); load(); }} onClose={() => { setTab(null); load(); }} />}
    </div>
  );
}

function Setup({ kind, areas, area, onClose, onDone }: { kind: 'area' | 'table' | 'takeaway'; areas: any[]; area?: string; onClose: () => void; onDone: (opened?: any) => void }) {
  const [name, setName] = useState('');
  const [seats, setSeats] = useState('4');
  const [areaId, setAreaId] = useState(area || areas[0]?.id || '');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        if (kind === 'area') { await rpc('commerce', 'save_dining_area', { p_id: null, p_name: name }); toast.success('Area added'); onDone(); }
        else if (kind === 'table') { await rpc('commerce', 'save_dining_table', { p_id: null, p_data: { area_id: areaId, name, seats: Number(seats) } }); toast.success(`Table ${name} added`); onDone(); }
        else onDone(await rpc('commerce', 'open_tab', { p_table: null, p_label: name, p_guests: null }));
      } catch (err: any) { setProblem(err.message); }
    });
  };
  const title = kind === 'area' ? 'Add an area' : kind === 'table' ? 'Add a table' : 'New takeaway order';
  return (
    <Modal title={title} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          {kind === 'table' && (
            <label>Area<select value={areaId} onChange={(e) => setAreaId(e.target.value)}>{areas.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></label>
          )}
          <label>{kind === 'takeaway' ? 'Customer name' : 'Name'}
            <input value={name} onChange={(e) => setName(e.target.value)} required autoFocus maxLength={kind === 'table' ? 30 : 60} placeholder={kind === 'area' ? 'Inside, Patio, Rooftop' : kind === 'table' ? '12' : 'Sara'} />
          </label>
          {kind === 'table' && <label>Seats<input type="number" min={1} max={50} value={seats} onChange={(e) => setSeats(e.target.value)} /></label>}
        </div>
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : kind === 'takeaway' ? 'Open order' : 'Add'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

// Same rounding as the register: tax per item line
const billOf = (items: any[]) => {
  const byItem = new Map<string, { qty: number; price: number; rate: number }>();
  items.forEach((i) => {
    const row = byItem.get(i.item_id) || { qty: 0, price: Number(i.unit_price), rate: Number(i.tax_rate) || 0 };
    row.qty += i.quantity;
    byItem.set(i.item_id, row);
  });
  let net = 0; let tax = 0;
  byItem.forEach((r) => { const g = cents(r.qty * r.price); net = cents(net + g); tax = cents(tax + cents(g * r.rate / 100)); });
  return { net, tax, total: cents(net + tax) };
};

function TabPanel({ tab, menu, currency, canEdit, shiftOpen, moveTo, mergeWith, onChange, onClose }: { tab: any; menu: any[]; currency: string; canEdit: boolean; shiftOpen: boolean; moveTo: { id: string; name: string }[]; mergeWith: { id: string; label: string }[]; onChange: (t: any) => void; onClose: () => void }) {
  const [search, setSearch] = useState('');
  const [note, setNote] = useState('');
  const [paying, setPaying] = useState(false);
  const [targetTable, setTargetTable] = useState('');
  const [targetTab, setTargetTab] = useState('');
  const [staff, setStaff] = useState<{ user_id: string; email: string }[]>([]);
  const [server, setServer] = useState('');
  const [reason, setReason] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => { rpc('commerce', 'tab_staff').then((list: any) => setStaff(list || [])).catch(() => setStaff([])); }, []);
  const open = tab.status === 'open' || tab.status === 'bill';
  const unpaid = tab.items.filter((i: any) => !i.order_id);
  const firstCourse = sendableNow(unpaid);
  const held = heldCourses(unpaid);
  const bill = billOf(unpaid.filter((i: any) => i.item_id));
  const list = useMemo(() => {
    const q = search.trim().toLowerCase();
    return (q ? menu.filter((m) => m.name.toLowerCase().includes(q)) : menu).slice(0, 60);
  }, [menu, search]);

  const act = (fn: () => Promise<any>, ok?: string) => run(async () => {
    try { const t = await fn(); onChange(t); if (ok) toast.success(ok); } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });
  const add = (item: any) => act(async () => { const t = await rpc('commerce', 'add_tab_item', { p_tab: tab.id, p_item: item.id, p_quantity: 1, p_note: note || null }); setNote(''); return t; });

  return (
    <Modal title={tab.label} onClose={onClose}>
      <div className={s.tabGrid}>
        <div>
          <h3 style={{ marginTop: 0 }}>On the bill</h3>
          {tab.items.length === 0 ? <p className="muted">Nothing yet. Tap dishes on the right to add them.</p> : (
            <ul className={s.lines}>
              {tab.items.map((i: any) => {
                const [tone, label] = i.order_id ? ['paid', 'Paid'] : KITCHEN[i.kitchen_status] || ['', i.kitchen_status];
                return (
                  <li key={i.id}>
                    <span>{i.quantity} × {i.name}{i.note && <><br /><small className="muted">{i.note}</small></>}</span>
                    <span style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
                      {canEdit && open && !i.order_id && (
                        <>
                          <select aria-label={`Seat for ${i.name}`} value={i.seat ?? ''} disabled={busy} style={{ width: 'auto' }}
                            onChange={(e) => act(() => rpc('commerce', 'tab_set_seat', { p_item: i.id, p_seat: e.target.value ? Number(e.target.value) : null }))}>
                            <option value="">No seat</option>
                            {seatOptions().map((n) => <option key={n} value={n}>Seat {n}</option>)}
                          </select>
                          {i.kitchen_status === 'pending' && (
                            <select aria-label={`Course for ${i.name}`} value={i.course ?? 1} disabled={busy} style={{ width: 'auto' }}
                              onChange={(e) => act(() => rpc('commerce', 'tab_set_course', { p_item: i.id, p_course: Number(e.target.value) }))}>
                              {courseOptions().map((n) => <option key={n} value={n}>Course {n}</option>)}
                            </select>
                          )}
                        </>
                      )}
                      <span className={`badge ${tone}`}>{label}</span>
                      <span className={s.num}>{amount(i.quantity * i.unit_price, currency)}</span>
                      {canEdit && open && !i.order_id && <button type="button" className="small" aria-label={`Remove ${i.name}`} disabled={busy} onClick={() => act(() => rpc('commerce', 'tab_action', { p_tab: tab.id, p_action: 'void_item', p_item: i.id }))}>×</button>}
                    </span>
                  </li>
                );
              })}
            </ul>
          )}
          <div className={s.total}><span>Still to pay (with tax)</span><span className={s.num}>{amount(bill.total, currency)}</span></div>
          {Number(tab.tips) > 0 && <p className="muted small">Tips on this bill: {amount(tab.tips, currency)}</p>}
          {canEdit && open && (
            <div className="form-actions" style={{ flexWrap: 'wrap' }}>
              <button type="button" className="primary" disabled={busy || firstCourse === 0} onClick={() => act(() => rpc('commerce', 'tab_action', { p_tab: tab.id, p_action: 'send' }), 'Sent to the kitchen')}>Send to kitchen{firstCourse ? ` (${firstCourse})` : ''}</button>
              {held.map((n) => (
                <button key={n} type="button" disabled={busy} onClick={() => act(() => rpc('commerce', 'tab_fire_course', { p_tab: tab.id, p_course: n }), `Course ${n} sent to the kitchen`)}>Fire course {n}</button>
              ))}
              {tab.status === 'open'
                ? <button type="button" disabled={busy || unpaid.length === 0} onClick={() => act(() => rpc('commerce', 'tab_action', { p_tab: tab.id, p_action: 'bill' }))}>Bill requested</button>
                : <button type="button" disabled={busy} onClick={() => act(() => rpc('commerce', 'tab_action', { p_tab: tab.id, p_action: 'reopen' }))}>Back to occupied</button>}
              <button type="button" disabled={busy || unpaid.length === 0 || !shiftOpen} title={shiftOpen ? '' : 'Open the till first'} onClick={() => setPaying(true)}>Take payment</button>
              {unpaid.length === 0 && <button type="button" disabled={busy} onClick={() => act(() => rpc('commerce', 'tab_action', { p_tab: tab.id, p_action: 'close_empty' }), 'Table is free again')}>Free the table</button>}
            </div>
          )}
          {canEdit && open && (
            <div className="form-grid" style={{ marginTop: 12 }}>
              {tab.table_id && (
                <label>Move this bill to a free table
                  <span style={{ display: 'flex', gap: 6 }}>
                    <select value={targetTable} onChange={(e) => setTargetTable(e.target.value)} disabled={busy}>
                      <option value="">Choose a table</option>
                      {moveTo.map((t) => <option key={t.id} value={t.id}>Table {t.name}</option>)}
                    </select>
                    <button type="button" disabled={busy || !targetTable} onClick={() => act(() => rpc('commerce', 'tab_move', { p_tab: tab.id, p_table: targetTable }), 'Bill moved')}>Move</button>
                  </span>
                </label>
              )}
              <label>Merge another open bill into this one
                <span style={{ display: 'flex', gap: 6 }}>
                  <select value={targetTab} onChange={(e) => setTargetTab(e.target.value)} disabled={busy}>
                    <option value="">Choose a bill</option>
                    {mergeWith.map((t) => <option key={t.id} value={t.id}>{t.label}</option>)}
                  </select>
                  <button type="button" disabled={busy || !targetTab} onClick={() => act(() => rpc('commerce', 'tab_merge', { p_from: targetTab, p_into: tab.id }), 'Bills merged')}>Merge</button>
                </span>
              </label>
              <label>Hand this bill to another team member
                <span style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                  <select value={server} onChange={(e) => setServer(e.target.value)} disabled={busy}>
                    <option value="">Choose a person</option>
                    {staff.map((p) => <option key={p.user_id} value={p.user_id}>{p.email}</option>)}
                  </select>
                  <input value={reason} onChange={(e) => setReason(e.target.value)} placeholder="Why, e.g. end of shift" maxLength={200} aria-label="Reason for handing over" />
                  <button type="button" disabled={busy || !server || reason.trim().length < 3}
                    onClick={() => act(() => rpc('commerce', 'tab_transfer_server', { p_tab: tab.id, p_server: server, p_reason: reason }), 'Bill handed over')}>Hand over</button>
                </span>
              </label>
            </div>
          )}
          {!open && <p className="notice">This bill is closed.</p>}
        </div>
        {canEdit && open && (
          <div>
            <h3 style={{ marginTop: 0 }}>Add dishes</h3>
            <input type="search" value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Search the menu" aria-label="Search the menu" />
            <input value={note} onChange={(e) => setNote(e.target.value)} placeholder="Note for the next dish, like no onion" maxLength={200} style={{ marginTop: 6 }} aria-label="Note for the kitchen" />
            <div className={s.menu}>
              {list.map((m) => (
                <button key={m.id} type="button" disabled={busy} onClick={() => add(m)}>
                  {m.name}<small>{amount(m.price, currency)} · {m.station}</small>
                </button>
              ))}
              {list.length === 0 && <p className="muted">No dishes match. Items with a price show up here.</p>}
            </div>
          </div>
        )}
      </div>
      {paying && <PayTab tab={tab} items={unpaid.filter((i: any) => i.item_id)} currency={currency} onClose={() => setPaying(false)} onDone={(t) => { setPaying(false); onChange(t); if (t.status === 'closed') onClose(); }} />}
    </Modal>
  );
}

type Share = { method: 'cash' | 'card'; tendered: string };

function PayTab({ tab, items, currency, onClose, onDone }: { tab: any; items: any[]; currency: string; onClose: () => void; onDone: (tab: any) => void }) {
  const [mode, setMode] = useState<'all' | 'items' | 'even'>('all');
  const [picked, setPicked] = useState<string[]>([]);
  const [people, setPeople] = useState(2);
  const [shares, setShares] = useState<Share[]>([{ method: 'card', tendered: '' }, { method: 'card', tendered: '' }]);
  const [method, setMethod] = useState<'cash' | 'card'>('card');
  const [tendered, setTendered] = useState('');
  const [tip, setTip] = useState('');
  const [tipMethod, setTipMethod] = useState<'cash' | 'card'>('card');
  const [tipSettings, setTipSettings] = useState<TipSettings>(DEFAULT_TIP_SETTINGS);
  const [tipPick, setTipPick] = useState<TipValue>(NO_TIP);
  useEffect(() => { rpc('commerce', 'tip_settings_get').then((t: any) => setTipSettings(normaliseSettings(t))).catch(() => null); }, []);
  const [problem, setProblem] = useState('');
  const [clientId] = useState(() => newSaleId());
  const { busy, run } = useSubmit();

  const chosen = mode === 'items' ? items.filter((i) => picked.includes(i.id)) : items;
  const bill = billOf(chosen);
  // With tip buttons on, the customer picks a preset; otherwise staff type the tip as before
  const tipNow = cents(tipSettings.enabled ? tipPick.amount : Number(tip) || 0);
  const tipHow = tipSettings.enabled ? tipPick.method : tipMethod;
  useEffect(() => { setShares((old) => Array.from({ length: people }, (_, n) => old[n] || { method: 'card', tendered: '' })); }, [people]);

  // Even split: cents shared out so the parts add up exactly
  const parts = useMemo(() => {
    const totalCents = Math.round(bill.total * 100);
    const base = Math.floor(totalCents / people);
    return Array.from({ length: people }, (_, n) => (base + (n < totalCents - base * people ? 1 : 0)) / 100);
  }, [bill.total, people]);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setProblem('');
      let payments: any[] = [];
      if (mode === 'even') {
        const cash = shares.map((sh, n) => ({ ...sh, part: parts[n] })).filter((sh) => sh.method === 'cash');
        payments = shares.map((sh, n) => ({ ...sh, part: parts[n] })).filter((sh) => sh.method === 'card').map((sh) => ({ method: 'card', amount: sh.part.toFixed(2) }));
        if (cash.length) payments.push({ method: 'cash', tendered: cash.reduce((sum, sh) => cents(sum + (Number(sh.tendered) || sh.part)), 0).toFixed(2) });
      } else if (method === 'card') payments = [{ method: 'card', amount: bill.total.toFixed(2) }];
      else payments = [{ method: 'cash', tendered: (Number(tendered) || bill.total).toFixed(2) }];
      try {
        const result: any = await rpc('commerce', 'pay_tab', {
          p_tab: tab.id, p_client_id: clientId,
          p_data: { items: mode === 'items' ? picked : [], payments, tip: tipNow > 0 ? { amount: tipNow.toFixed(2), method: tipHow } : null }
        });
        toast.success(`Sale #${result.number} paid`, {
          detail: `${amount(result.total, currency)}${Number(result.change) > 0 ? ` · change ${amount(result.change, currency)}` : ''}${Number(result.tip) > 0 ? ` · tip ${amount(result.tip, currency)} kept apart from sales` : ''}`
        });
        orderWithFbr(result.id).then((d) => printReceipt(d)).catch(() => null);
        onDone(result.tab || await rpc('commerce', 'get_tab', { p_tab: tab.id }));
      } catch (err: any) { setProblem(err.message); }
    });
  };

  return (
    <Modal title={`Pay ${tab.label}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="segmented" role="radiogroup" aria-label="How to pay" style={{ display: 'flex', gap: 6, flexWrap: 'wrap', marginBottom: 12 }}>
          <button type="button" className={mode === 'all' ? 'primary' : ''} onClick={() => setMode('all')}>Whole bill</button>
          <button type="button" className={mode === 'items' ? 'primary' : ''} onClick={() => setMode('items')}>Split by items</button>
          <button type="button" className={mode === 'even' ? 'primary' : ''} onClick={() => setMode('even')}>Split evenly</button>
        </div>

        {mode === 'items' && (
          <ul className={s.lines}>
            {items.map((i) => (
              <li key={i.id}>
                <label className="inline" style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
                  <input type="checkbox" checked={picked.includes(i.id)} onChange={(e) => setPicked((p) => e.target.checked ? [...p, i.id] : p.filter((x) => x !== i.id))} />
                  {i.quantity} × {i.name}
                </label>
                <span className={s.num}>{amount(i.quantity * i.unit_price, currency)}</span>
              </li>
            ))}
          </ul>
        )}

        <div className={s.total}><span>{mode === 'items' ? 'These items' : 'Total'} (tax {amount(bill.tax, currency)})</span><span className={s.num}>{amount(bill.total, currency)}</span></div>

        {mode === 'even' ? (
          <div className={s.shares} style={{ marginTop: 12 }}>
            <label>Split between<input type="number" min={2} max={10} value={people} onChange={(e) => setPeople(Math.min(10, Math.max(2, Number(e.target.value) || 2)))} /></label>
            {shares.map((sh, n) => (
              <div key={n} className={s.share}>
                <span style={{ minWidth: 90 }}>Guest {n + 1}: <strong className={s.num}>{amount(parts[n], currency)}</strong></span>
                <select value={sh.method} aria-label={`Guest ${n + 1} pays by`} onChange={(e) => setShares((all) => all.map((x, k) => k === n ? { ...x, method: e.target.value as any } : x))}>
                  <option value="card">Card</option><option value="cash">Cash</option>
                </select>
                {sh.method === 'cash' && <input type="number" step="0.01" min={0} placeholder="Cash taken" aria-label={`Cash taken from guest ${n + 1}`} value={sh.tendered} onChange={(e) => setShares((all) => all.map((x, k) => k === n ? { ...x, tendered: e.target.value } : x))} style={{ maxWidth: 130 }} />}
              </div>
            ))}
            <p className="muted small">Rung up as one sale with a payment per guest. Cash from several guests is counted together.</p>
          </div>
        ) : (
          <div className="form-grid" style={{ marginTop: 12 }}>
            <label>Paid by<select value={method} onChange={(e) => setMethod(e.target.value as any)}><option value="card">Card</option><option value="cash">Cash</option></select></label>
            {method === 'cash' && <label>Cash taken<input type="number" step="0.01" min={0} value={tendered} onChange={(e) => setTendered(e.target.value)} placeholder={bill.total.toFixed(2)} /></label>}
          </div>
        )}

        {tipSettings.enabled ? (
          <TipPicker settings={tipSettings} base={tipBase(bill, tipSettings.on_pre_tax)} currency={currency} value={tipPick} onChange={setTipPick} />
        ) : (
          <>
            <div className="form-grid" style={{ marginTop: 12 }}>
              <label>Tip<input type="number" step="0.01" min={0} value={tip} onChange={(e) => setTip(e.target.value)} placeholder="0.00" /></label>
              <label>Tip paid by<select value={tipMethod} onChange={(e) => setTipMethod(e.target.value as any)}><option value="card">Card</option><option value="cash">Cash</option></select></label>
            </div>
            <p className="muted small">Tips are kept for your team and are not counted as sales.</p>
          </>
        )}
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions">
          <button type="submit" className="primary" disabled={busy || chosen.length === 0}>{busy ? 'Ringing up…' : `Take ${amount(cents(bill.total + tipNow), currency)}`}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
