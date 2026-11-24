import { useEffect, useMemo, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { RentalDrawer, RentalOrderForm, RentalStatus, when } from '@/components/SubscriptionRentals';
import { addDays } from '@/components/SubscriptionForms';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import s from '@/styles/subscriptions.module.css';
import Segmented from '@/components/ui/Segmented';

export default function Rentals() {
  return <AppShell><RentalsApp /></AppShell>;
}

const FILTERS = [
  { key: 'open', label: 'Open' },
  { key: 'out', label: 'Out now' },
  { key: 'quote', label: 'Quotes' },
  { key: 'returned', label: 'Returned' },
  { key: 'all', label: 'All' }
];
const OPEN = ['quote', 'reserved', 'picked_up', 'late'];
const DAYS = 14;


function RentalsApp() {
  const canEdit = !!useAccount()?.canEdit;
  const [orders, setOrders] = useState<any[] | null>(null);
  const [items, setItems] = useState<any[]>([]);
  const [board, setBoard] = useState<any>(null);
  const [from, setFrom] = useState(today());
  const [view, setView] = useState<'board' | 'list'>('board');
  const [show, setShow] = useState('open');
  const [q, setQ] = useState('');
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [openId, setOpenId] = useState<string | null>(null);

  const load = async () => {
    try {
      const [list, stock] = await Promise.all([rpc<any[]>('billing', 'list_rentals'), rpc<any[]>('billing', 'list_rental_items')]);
      setOrders(list);
      setItems(stock);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  const loadBoard = async () => {
    try {
      setBoard(await rpc('billing', 'rental_board', { p_from: from, p_days: DAYS }));
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);
  useEffect(() => {
    loadBoard();
  }, [from]);

  const refresh = () => {
    load();
    loadBoard();
  };

  const shown = useMemo(() => (orders || []).filter((row) => {
    if (show === 'open') return OPEN.includes(row.status);
    if (show === 'out') return ['picked_up', 'late'].includes(row.status);
    if (show === 'all') return true;
    return row.status === show;
  }).filter((row) => !q.trim() || `${row.number} ${row.customer_name} ${(row.lines || []).map((line: any) => line.name).join(' ')}`.toLowerCase().includes(q.trim().toLowerCase())).sort((a, b) => (OPEN.includes(a.status) ? a.pickup_at.localeCompare(b.pickup_at) : b.pickup_at.localeCompare(a.pickup_at))), [orders, show, q]);

  const out = (orders || []).filter((row) => ['picked_up', 'late'].includes(row.status));
  const late = out.filter((row) => row.status === 'late');
  const nextWeek = addDays(today(), 7);
  const pickups = (orders || []).filter((row) => row.status === 'reserved' && row.pickup_at.slice(0, 10) <= nextWeek);
  const booked = (orders || []).filter((row) => ['reserved', 'picked_up', 'late'].includes(row.status)).reduce((sum, row) => sum + Number(row.rental_total || 0), 0);
  const days = Array.from({ length: board?.days || DAYS }, (_, n) => addDays(board?.from || from, n));

  return (
    <div className="stack">
      <SubscriptionsNav />
      <div className="page-head">
        <div>
          <h1>Rentals</h1>
          <p className="muted">Book equipment out by the hour, day, week or month, take a deposit and get it back on time.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setAdding(true)}><Icon name="plus" size={16} /> New rental</button>}
      </div>

      <ErrorNotice title="Could not load rentals" message={error} onRetry={refresh} />
      <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'rental' : 'rentals'} shown</p>

      {!orders ? (error ? null : <SkeletonStats count={4} />) : (
        <div className={s.tiles}>
          <button type="button" className={s.tile} onClick={() => { setView('list'); setShow('out'); }}>
            <span className={s.tileLabel}><Icon name="arrow-up-right" size={15} /> Out now</span>
            <span className={s.tileValue}>{out.length}</span>
            <span className={s.tileNote}>{out.reduce((sum, row) => sum + (row.lines || []).reduce((n: number, line: any) => n + Number(line.quantity), 0), 0)} items with customers</span>
          </button>
          <button type="button" className={`${s.tile} ${late.length ? s.tileBad : ''}`} onClick={() => { setView('list'); setShow('out'); }}>
            <span className={s.tileLabel}><Icon name="warn" size={15} /> Late back</span>
            <span className={s.tileValue}>{late.length}</span>
            <span className={s.tileNote}>{late.length ? late.map((row) => row.customer_name).slice(0, 2).join(', ') : 'Everything is back on time'}</span>
          </button>
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="scheduler" size={15} /> Pickups this week</span>
            <span className={s.tileValue}>{pickups.length}</span>
            <span className={s.tileNote}>{pickups[0] ? `Next: ${pickups.sort((a, b) => a.pickup_at.localeCompare(b.pickup_at))[0].customer_name}, ${when(pickups[0].pickup_at)}` : 'Nothing reserved yet'}</span>
          </div>
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="money" size={15} /> Booked rental revenue</span>
            <span className={s.tileValue}>{money(booked)}</span>
            <span className={s.tileNote}>Reserved and out, before deposits</span>
          </div>
        </div>
      )}

      <div className={s.toolbar}>
        <Segmented label="View" size="sm" value={view} onChange={setView} options={[{ value: 'board', label: 'Availability' }, { value: 'list', label: 'Bookings' }]} />
        {view === 'board' ? (
          <div className={s.heroActions} style={{ marginLeft: 'auto' }}>
            <button type="button" className="small" aria-label="Previous two weeks" onClick={() => setFrom(addDays(from, -DAYS))}><Icon name="chevron-left" size={14} /></button>
            <button type="button" className="small" onClick={() => setFrom(today())} disabled={from === today()}>Today</button>
            <button type="button" className="small" aria-label="Next two weeks" onClick={() => setFrom(addDays(from, DAYS))}><Icon name="chevron-right" size={14} /></button>
          </div>
        ) : (
          <>
            <input type="search" aria-label="Search rentals" placeholder="Search customer, number or item" value={q} onChange={(e) => setQ(e.target.value)} style={{ minHeight: 44 }} />
            <Segmented label="Show rentals" size="sm" value={show} onChange={setShow} options={FILTERS.map((item) => ({ value: item.key, label: item.label }))} />
          </>
        )}
      </div>

      {orders && items.length === 0 ? (
        <div className="card">
          <EmptyState icon="item" title="Nothing to rent out yet" line="Add the equipment you lend out, like coffee machines or printers, with how many you own and the price per day or week."
            action={canEdit ? { label: 'New rental item', href: '/dashboard/subscriptions/items?new=1' } : undefined} />
        </div>
      ) : view === 'board' ? (
        !board ? <SkeletonTable rows={4} columns={8} /> : (
          <div className="card" style={{ padding: 0, display: 'grid', gap: 0 }}>
            <div className={s.boardWrap}>
              <div className={s.board} style={{ ['--days' as any]: days.length }} role="table" aria-label="Units booked per day">
                <div className={`${s.boardRow} ${s.boardHead}`} role="row">
                  <div className={s.boardItem} role="columnheader"><span className="muted small">Item</span></div>
                  {days.map((day) => {
                    const date = new Date(`${day}T00:00:00`);
                    const weekend = [0, 6].includes(date.getDay());
                    return (
                      <div key={day} role="columnheader" className={`${s.dayHead} ${day === today() ? s.isToday : ''} ${weekend ? s.isWeekend : ''}`}>
                        {date.toLocaleDateString(undefined, { weekday: 'narrow' })}<strong>{date.getDate()}</strong>
                      </div>
                    );
                  })}
                </div>
                {(board.items || []).map((item: any) => (
                  <div key={item.id} className={s.boardRow} role="row">
                    <div className={s.boardItem} role="rowheader"><strong>{item.name}</strong><span className={s.sub}>{item.units} owned</span></div>
                    {(item.booked || []).map((count: number, n: number) => {
                      const tone = count === 0 ? s.free : count >= item.units ? s.full : s.some;
                      return (
                        <div key={n} role="cell" className={`${s.dayCell} ${tone}`} title={`${days[n]}: ${count} of ${item.units} booked`} aria-label={`${days[n]}: ${count} of ${item.units} booked`}>
                          {count > 0 ? `${count}/${item.units}` : ''}
                        </div>
                      );
                    })}
                    {(item.bookings || []).length > 0 && (
                      <div className={s.bookings}>
                        {item.bookings.map((booking: any) => (
                          <button key={`${booking.order_id}-${item.id}`} type="button" className={s.booking} onClick={() => setOpenId(booking.order_id)}>
                            <RentalStatus status={booking.status} /> {booking.number} · {booking.customer_name} · {booking.quantity}× · {when(booking.start)} → {when(booking.end)}
                          </button>
                        ))}
                      </div>
                    )}
                  </div>
                ))}
              </div>
            </div>
            <div className={s.legend} style={{ padding: '10px 14px', borderTop: '1px solid var(--border)' }}>
              <span><i style={{ background: 'var(--sunken)' }} />All free</span>
              <span><i style={{ background: 'color-mix(in srgb, var(--accent) 40%, var(--surface))' }} />Some booked</span>
              <span><i style={{ background: 'color-mix(in srgb, var(--danger) 40%, var(--surface))' }} />Fully booked</span>
              <span>Quotes don’t hold stock until reserved</span>
            </div>
          </div>
        )
      ) : !orders ? (error ? null : <SkeletonTable rows={4} columns={6} />) : shown.length === 0 ? (
        <div className="card">
          <EmptyState compact icon="scheduler" title={orders.length ? 'Nothing here' : 'No rentals yet'}
            line={orders.length ? 'Try another filter.' : 'Book an item out to a customer. You can save it as a quote first.'}
            action={orders.length ? { label: 'Clear filters', onClick: () => { setShow('all'); setQ(''); } } : canEdit ? { label: 'New rental', onClick: () => setAdding(true) } : undefined} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table className={s.collapse}>
            <thead><tr><th>Rental</th><th className={s.lo}>Items</th><th>Status</th><th className={s.lo}>Pickup</th><th>Return</th><th className="num">Total</th></tr></thead>
            <tbody>
              {shown.map((row) => (
                <tr key={row.id} onClick={() => setOpenId(row.id)} style={{ cursor: 'pointer' }}>
                  <td className="wrap">
                    <div className={s.name}>
                      <button type="button" className="link" style={{ fontWeight: 600, textAlign: 'left', padding: 0 }} onClick={(e) => { e.stopPropagation(); setOpenId(row.id); }}>{row.customer_name}</button>
                      <span className={s.sub}>{row.number}</span>
                    </div>
                  </td>
                  <td className={`wrap ${s.lo}`}>{(row.lines || []).map((line: any) => <div key={line.rental_item_id}>{line.quantity > 1 ? `${line.quantity} × ` : ''}{line.name}</div>)}</td>
                  <td><RentalStatus status={row.status} />{row.invoice && <div className={s.sub}>Invoiced</div>}</td>
                  <td className={s.lo}>{when(row.pickup_at)}</td>
                  <td><span className={row.status === 'late' ? s.late : ''}>{when(row.return_at)}</span></td>
                  <td className="num">{money(row.rental_total)}{Number(row.deposit_total) > 0 && <div className={s.sub}>+ {money(row.deposit_total)} deposit</div>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {adding && <RentalOrderForm items={items} onClose={() => setAdding(false)} onSaved={(id) => { refresh(); setOpenId(id); }} />}
      <RentalDrawer orderId={openId} items={items} canEdit={canEdit} onClose={() => setOpenId(null)} onChanged={refresh} />
    </div>
  );
}
