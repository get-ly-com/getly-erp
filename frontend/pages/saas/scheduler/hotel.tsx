import { FormEvent, useEffect, useMemo, useState } from 'react';
import Link from 'next/link';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import SchedulerNav, { addDays, dayLabel } from '@/components/SchedulerNav';
import { toast } from '@/components/Toast';
import { money, today } from '@/lib/api';
import { parseCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function Hotel() {
  return <AppShell><HotelApp /></AppShell>;
}

const DAYS = 14;
const STATUS: Record<string, string> = { booked: 'Booked', checked_in: 'In house', checked_out: 'Checked out', cancelled: 'Cancelled', no_show: 'No-show' };
const BADGE: Record<string, string> = { booked: 'booked', checked_in: 'in_progress', checked_out: 'completed', cancelled: 'cancelled', no_show: 'no_show' };
const KINDS: Record<string, string> = { booking_com: 'Booking.com', expedia: 'Expedia', airbnb: 'Airbnb', other: 'Other channel' };

function HotelApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const isManager = !!account?.isManager;
  const [from, setFrom] = useState(today());
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'desk' | 'rooms' | 'channels'>('desk');
  const [editing, setEditing] = useState<any>(null);
  const [room, setRoom] = useState<any>(null);
  const [plan, setPlan] = useState<any>(null);
  const [channel, setChannel] = useState<any>(null);
  const [importing, setImporting] = useState<any>(null);
  const [chain, setChain] = useState<any>(null);
  const [prop, setProp] = useState('');

  const load = async () => {
    try {
      const [overview, list] = await Promise.all([
        rpc('scheduler', 'hotel_overview', { p_from: from, p_days: DAYS }),
        rpc('scheduler', 'hotel_chain_list', {})
      ]);
      setData(overview);
      setChain(list);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, [from]);

  const days = useMemo(() => Array.from({ length: data?.days || DAYS }, (_, n) => addDays(data?.from || from, n)), [data, from]);
  const properties: any[] = chain?.properties || [];
  // A single hotel has no properties, so nothing is filtered and the page works as before
  const inProp = (x: any) => !prop || x.property_id === prop;
  const rooms: any[] = (data?.rooms || []).filter(inProp);
  const stays: any[] = (data?.reservations || []).filter(inProp);
  const view = useMemo(() => {
    if (!data || !prop) return data;
    const plans = (data.rate_plans || []).filter((p: any) => !p.property_id || p.property_id === prop);
    const types = Array.from(new Set(rooms.filter((r) => r.is_active).map((r) => r.room_type))) as string[];
    const availability = types.map((t) => ({
      room_type: t,
      nights: days.map((d) => rooms.filter((r) => r.is_active && r.room_type === t).length
        - stays.filter((s) => s.room_type === t && ['booked', 'checked_in'].includes(s.status) && s.check_in <= d && s.check_out > d).length)
    }));
    return { ...data, rooms, reservations: stays, rate_plans: plans, availability };
  }, [data, prop, days]);
  const now = data?.today || today();
  const arrivals = stays.filter((s) => s.status === 'booked' && s.check_in === now);
  const departures = stays.filter((s) => s.status === 'checked_in' && s.check_out <= now);
  const inHouse = stays.filter((s) => s.status === 'checked_in');
  const unassigned = stays.filter((s) => s.status === 'booked' && !s.room_id);
  const activeRooms = rooms.filter((r) => r.is_active).length;

  const stayOn = (roomId: string, day: string) => stays.find((s) => s.room_id === roomId && ['booked', 'checked_in', 'checked_out'].includes(s.status) && s.check_in <= day && s.check_out > day);

  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head">
        <div>
          <h1>Hotel</h1>
          <p className="muted">Rooms, rates and stays in one place. Bookings from Booking.com and Expedia land here too, and a room can never be sold twice for the same night.</p>
        </div>
        <div style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
          {properties.length > 0 && (
            <select aria-label="Property" value={prop} onChange={(e) => setProp(e.target.value)}>
              <option value="">All properties</option>
              {properties.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
          )}
          {canEdit && rooms.length > 0 && <button className="primary" onClick={() => setEditing({})}><Icon name="plus" size={16} /> New stay</button>}
        </div>
      </div>
      {error && <p className="error">{error}</p>}

      <nav className="subnav" aria-label="Hotel">
        {([['desk', 'Front desk'], ['rooms', 'Rooms and rates'], ['channels', 'Channels']] as const).map(([key, label]) => (
          <a key={key} href={`#${key}`} className={tab === key ? 'active' : ''} onClick={(e) => { e.preventDefault(); setTab(key); }}>{label}</a>
        ))}
      </nav>

      {!data ? (error ? null : <><SkeletonStats count={4} /><SkeletonTable rows={6} columns={6} /></>) : tab === 'desk' ? (
        rooms.length === 0 ? (
          <EmptyState icon="scheduler" title="Add your rooms first" line="Add each room with its type (Double, Suite) and a rate per night. Then you can take bookings and connect channels."
            action={isManager ? { label: 'Add a room', onClick: () => { setTab('rooms'); setRoom({}); } } : undefined} />
        ) : (
          <>
            <div className="stats">
              <div className="card"><span className="stat-label">Arriving today</span><span className="stat-value">{arrivals.length}</span><span className="muted">{arrivals.slice(0, 2).map((s) => s.guest_name).join(', ') || 'No arrivals'}</span></div>
              <div className="card"><span className="stat-label">In house</span><span className="stat-value">{inHouse.length} / {activeRooms}</span><span className="muted">{activeRooms ? Math.round((inHouse.length / activeRooms) * 100) : 0}% of rooms occupied</span></div>
              <div className="card"><span className="stat-label">Due to check out</span><span className="stat-value">{departures.length}</span><span className="muted">{departures.slice(0, 2).map((s) => s.guest_name).join(', ') || 'Nobody yet'}</span></div>
              <div className="card"><span className="stat-label">Need a room</span><span className="stat-value">{unassigned.length}</span><span className="muted">{unassigned.length ? 'Channel bookings with no free room. Possible overbooking.' : 'Every booking has a room'}</span></div>
            </div>

            {[...arrivals, ...departures, ...unassigned].length > 0 && (
              <div className="card stack">
                <h2>To do today</h2>
                <div className="table-wrap"><table>
                  <thead><tr><th>Guest</th><th>Room</th><th>Stay</th><th>What next</th></tr></thead>
                  <tbody>
                    {[...arrivals, ...departures, ...unassigned.filter((s) => !arrivals.includes(s))].map((s) => (
                      <tr key={s.id}>
                        <td>{s.guest_name}{s.channel && <div className="muted">{s.channel} · {s.external_ref}</div>}</td>
                        <td>{s.room_number || <span className="badge overdue">No room</span>}</td>
                        <td>{dayLabel(s.check_in)} to {dayLabel(s.check_out)}</td>
                        <td><Link href={`/saas/scheduler/folio?id=${s.id}`}>{s.status === 'checked_in' ? 'Check out' : s.room_id ? 'Check in' : 'Assign a room'}</Link></td>
                      </tr>
                    ))}
                  </tbody>
                </table></div>
              </div>
            )}

            <div className="card stack">
              <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
                <h2 style={{ marginRight: 'auto' }}>Rooms by night</h2>
                <button type="button" className="small" aria-label="Previous two weeks" onClick={() => setFrom(addDays(from, -DAYS))}><Icon name="chevron-left" size={14} /></button>
                <button type="button" className="small" onClick={() => setFrom(today())} disabled={from === today()}>Today</button>
                <button type="button" className="small" aria-label="Next two weeks" onClick={() => setFrom(addDays(from, DAYS))}><Icon name="chevron-right" size={14} /></button>
              </div>
              <div className="table-wrap">
                <table style={{ fontSize: 13 }}>
                  <thead>
                    <tr><th>Room</th>{days.map((d) => <th key={d} style={{ textAlign: 'center', whiteSpace: 'nowrap', background: d === now ? 'var(--hover)' : undefined }}>{dayLabel(d)}</th>)}</tr>
                  </thead>
                  <tbody>
                    {(view.availability || []).map((a: any) => (
                      <tr key={`free-${a.room_type}`}>
                        <td className="muted">{a.room_type} free</td>
                        {a.nights.map((n: number, i: number) => <td key={i} style={{ textAlign: 'center', color: n < 0 ? 'var(--danger)' : n === 0 ? 'var(--muted)' : undefined, fontWeight: 600 }}>{n}</td>)}
                      </tr>
                    ))}
                    {rooms.filter((r) => r.is_active).map((r) => (
                      <tr key={r.id}>
                        <td style={{ whiteSpace: 'nowrap' }}><strong>{r.number}</strong> <span className="muted">{r.room_type}</span></td>
                        {days.map((d) => {
                          const s = stayOn(r.id, d);
                          const first = s && (s.check_in === d || d === days[0]);
                          return (
                            <td key={d} style={{ padding: 2, background: s ? (s.status === 'checked_in' ? 'var(--accent-soft, #e6f0ff)' : s.status === 'checked_out' ? 'var(--hover)' : 'var(--good-soft, #e7f6ec)') : undefined }}>
                              {s ? (
                                <Link href={`/saas/scheduler/folio?id=${s.id}`} title={`${s.guest_name}, ${STATUS[s.status]}`} style={{ display: 'block', fontSize: 12, overflow: 'hidden', whiteSpace: 'nowrap', textOverflow: 'ellipsis', maxWidth: 90, color: 'inherit' }}>
                                  {first ? s.guest_name : ' '}
                                </Link>
                              ) : canEdit ? (
                                <button type="button" aria-label={`Book room ${r.number} on ${d}`} onClick={() => setEditing({ room_id: r.id, check_in: d, check_out: addDays(d, 1) })}
                                  style={{ width: '100%', minHeight: 22, border: 0, background: 'transparent', cursor: 'pointer' }} />
                              ) : null}
                            </td>
                          );
                        })}
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
              <p className="muted" style={{ fontSize: 13 }}>Click an empty night to book it. Click a guest to open their folio.</p>
            </div>

            <div className="card stack">
              <h2>Stays in these two weeks</h2>
              <div className="table-wrap"><table>
                <thead><tr><th>#</th><th>Guest</th><th>Room</th><th>Arrive</th><th>Leave</th><th>From</th><th>Status</th><th style={{ textAlign: 'right' }}>Rate</th></tr></thead>
                <tbody>
                  {stays.map((s) => (
                    <tr key={s.id}>
                      <td><Link href={`/saas/scheduler/folio?id=${s.id}`}>{s.number}</Link></td>
                      <td>{s.guest_name}</td>
                      <td>{s.room_number || s.room_type}</td>
                      <td>{dayLabel(s.check_in)}</td>
                      <td>{dayLabel(s.check_out)}</td>
                      <td>{s.channel || (s.source === 'desk' ? 'Front desk' : s.source)}</td>
                      <td><span className={`badge ${BADGE[s.status]}`}>{STATUS[s.status]}</span></td>
                      <td style={{ textAlign: 'right' }}>{money(s.nightly_rate)}</td>
                    </tr>
                  ))}
                  {stays.length === 0 && <tr><td colSpan={8} className="muted">No stays in these dates yet.</td></tr>}
                </tbody>
              </table></div>
            </div>
          </>
        )
      ) : tab === 'rooms' ? (
        <RoomsTab data={view} properties={properties} isManager={isManager} onRoom={setRoom} onPlan={setPlan} />
      ) : (
        <ChannelsTab data={data} isManager={isManager} canEdit={canEdit} onChannel={setChannel} onImport={setImporting} />
      )}

      {editing && <StayForm stay={editing} data={view} properties={properties} property={prop} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
      {room && <RoomForm room={room} properties={properties} property={prop} onClose={() => setRoom(null)} onSaved={() => { setRoom(null); load(); }} />}
      {plan && <PlanForm plan={plan} properties={properties} types={Array.from(new Set(rooms.map((r) => r.room_type)))} onClose={() => setPlan(null)} onSaved={() => { setPlan(null); load(); }} />}
      {channel && <ChannelForm channel={channel} onClose={() => setChannel(null)} onSaved={() => { setChannel(null); load(); }} />}
      {importing && <ImportForm channel={importing} onClose={() => setImporting(null)} onDone={() => { setImporting(null); load(); }} />}
    </div>
  );
}

function RoomsTab({ data, properties, isManager, onRoom, onPlan }: { data: any; properties: any[]; isManager: boolean; onRoom: (r: any) => void; onPlan: (p: any) => void }) {
  const propName = (id: string) => properties.find((p) => p.id === id)?.name || '';
  return (
    <>
      <div className="card stack">
        <div style={{ display: 'flex', alignItems: 'center' }}>
          <h2 style={{ marginRight: 'auto' }}>Rooms</h2>
          {isManager && <button className="small" onClick={() => onRoom({})}><Icon name="plus" size={14} /> Add a room</button>}
        </div>
        <div className="table-wrap"><table>
          <thead><tr><th>Room</th><th>Type</th>{properties.length > 0 && <th>Property</th>}<th>Floor</th><th>Sleeps</th><th>Status</th><th /></tr></thead>
          <tbody>
            {data.rooms.map((r: any) => (
              <tr key={r.id}>
                <td><strong>{r.number}</strong></td><td>{r.room_type}</td>{properties.length > 0 && <td>{propName(r.property_id) || <span className="muted">Not placed</span>}</td>}<td>{r.floor || ''}</td><td>{r.max_guests}</td>
                <td><span className={`badge ${r.is_active ? 'active' : 'inactive'}`}>{r.is_active ? 'In use' : 'Out of service'}</span></td>
                <td style={{ textAlign: 'right' }}>{isManager && <button className="small" onClick={() => onRoom(r)}>Edit</button>}</td>
              </tr>
            ))}
            {data.rooms.length === 0 && <tr><td colSpan={6} className="muted">No rooms yet.</td></tr>}
          </tbody>
        </table></div>
      </div>
      <div className="card stack">
        <div style={{ display: 'flex', alignItems: 'center' }}>
          <h2 style={{ marginRight: 'auto' }}>Rate plans</h2>
          {isManager && data.rooms.length > 0 && <button className="small" onClick={() => onPlan({})}><Icon name="plus" size={14} /> Add a rate</button>}
        </div>
        <p className="muted">The price per night for each room type, like Room only or Bed and breakfast. New stays use the cheapest active rate unless you pick one.</p>
        <div className="table-wrap"><table>
          <thead><tr><th>Rate</th><th>Room type</th><th>Includes</th><th style={{ textAlign: 'right' }}>Per night</th><th /></tr></thead>
          <tbody>
            {data.rate_plans.map((p: any) => (
              <tr key={p.id} style={{ opacity: p.is_active ? 1 : 0.6 }}>
                <td>{p.name}{properties.length > 0 && <div className="muted">{p.property_id ? propName(p.property_id) : 'Central, all properties'}</div>}</td><td>{p.room_type}</td><td>{p.includes || ''}</td><td style={{ textAlign: 'right' }}>{money(p.nightly_rate)}</td>
                <td style={{ textAlign: 'right' }}>{isManager && <button className="small" onClick={() => onPlan(p)}>Edit</button>}</td>
              </tr>
            ))}
            {data.rate_plans.length === 0 && <tr><td colSpan={5} className="muted">No rates yet.</td></tr>}
          </tbody>
        </table></div>
      </div>
    </>
  );
}

function ChannelsTab({ data, isManager, canEdit, onChannel, onImport }: { data: any; isManager: boolean; canEdit: boolean; onChannel: (c: any) => void; onImport: (c: any) => void }) {
  const origin = typeof window !== 'undefined' ? window.location.origin : '';
  return (
    <>
      <div className="card stack">
        <div style={{ display: 'flex', alignItems: 'center' }}>
          <h2 style={{ marginRight: 'auto' }}>Booking channels</h2>
          {isManager && <button className="small" onClick={() => onChannel({ kind: 'booking_com', name: 'Booking.com' })}><Icon name="plus" size={14} /> Add a channel</button>}
        </div>
        <p className="muted">
          What works today: bookings come in through your webhook address or a CSV export from the channel's extranet, each one only once, and get a free room straight away.
          Your free rooms per night are queued for each channel. Sending them out to Booking.com or Expedia needs partner access from them (see below), which Get-ly does not have yet.
        </p>
        {data.channels.length === 0 ? <p className="muted">No channels yet.</p> : data.channels.map((c: any) => (
          <div key={c.id} className="card stack" style={{ boxShadow: 'none' }}>
            <div style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
              <strong style={{ marginRight: 'auto' }}>{c.name} <span className="muted">{KINDS[c.kind]}</span></strong>
              <span className={`badge ${c.is_active ? 'pending' : 'inactive'}`}>{c.is_active ? 'Taking bookings in, keys needed to send rooms out' : 'Paused'}</span>
              {canEdit && <button className="small" onClick={() => onImport(c)}>Import CSV</button>}
              {isManager && <button className="small" onClick={() => onChannel(c)}>Edit</button>}
            </div>
            <div className="muted" style={{ fontSize: 13 }}>
              {c.inbound_count} bookings received{c.last_inbound_at ? `, last ${new Date(c.last_inbound_at).toLocaleString()}` : ''} · {c.queued} nights of availability waiting to send
            </div>
            {isManager && c.inbound_token && (
              <label>Webhook address (keep it secret)
                <input readOnly value={`${origin}/api/hotel/inbound?token=${c.inbound_token}`} onFocus={(e) => e.target.select()} />
              </label>
            )}
            <details>
              <summary>What {KINDS[c.kind]} needs before rooms can be sent out</summary>
              {c.kind === 'booking_com' && <p className="muted">Booking.com Connectivity Partner approval, then your hotel ID and the machine account username and password they issue. Until then, export reservations from the extranet and import the CSV here.</p>}
              {c.kind === 'expedia' && <p className="muted">Expedia Partner Central EQC API access for your property ID, with the API username and password Expedia issues. Until then, export from Partner Central and import the CSV here.</p>}
              {c.kind !== 'booking_com' && c.kind !== 'expedia' && <p className="muted">That channel's partner API keys. Any service that can send a web request can post bookings to the webhook address now.</p>}
              <p className="muted">Webhook body (JSON, one booking or a list): <code>{'{"reservation_id":"123","status":"new|modified|cancelled","guest_name":"…","guest_email":"…","room_type":"Double","check_in":"2026-12-01","check_out":"2026-12-03","nightly_rate":120}'}</code></p>
            </details>
          </div>
        ))}
      </div>
      {isManager && data.recent_inbound.length > 0 && (
        <div className="card stack">
          <h2>Recent bookings received</h2>
          <div className="table-wrap"><table>
            <thead><tr><th>When</th><th>How</th><th>Reference</th><th>Result</th><th>Note</th></tr></thead>
            <tbody>
              {data.recent_inbound.map((l: any) => (
                <tr key={l.id}>
                  <td>{new Date(l.created_at).toLocaleString()}</td><td>{l.via === 'csv' ? 'CSV' : 'Webhook'}</td><td>{l.external_ref}</td>
                  <td><span className={`badge ${l.outcome === 'failed' ? 'failed' : l.outcome === 'created' || l.outcome === 'updated' ? 'active' : 'cancelled'}`}>{l.outcome}</span></td>
                  <td className="muted">{l.message}</td>
                </tr>
              ))}
            </tbody>
          </table></div>
        </div>
      )}
    </>
  );
}

function StayForm({ stay, data: all, properties, property, onClose, onSaved }: { stay: any; data: any; properties: any[]; property: string; onClose: () => void; onSaved: () => void }) {
  const { busy, run } = useSubmit();
  const [error, setError] = useState('');
  const startProp = stay.property_id || (all?.rooms || []).find((r: any) => r.id === stay.room_id)?.property_id || property || properties[0]?.id || '';
  const [propId, setPropId] = useState<string>(properties.length ? startProp : '');
  const data = propId
    ? { ...all, rooms: (all?.rooms || []).filter((r: any) => r.property_id === propId), rate_plans: (all?.rate_plans || []).filter((p: any) => !p.property_id || p.property_id === propId) }
    : all;
  const types = Array.from(new Set((data?.rooms || []).filter((r: any) => r.is_active).map((r: any) => r.room_type))) as string[];
  const startRoom = (data?.rooms || []).find((r: any) => r.id === stay.room_id);
  const [form, setForm] = useState<any>({
    guest_name: stay.guest_name || '', guest_email: stay.guest_email || '', guest_phone: stay.guest_phone || '',
    adults: stay.adults || 1, check_in: stay.check_in || today(), check_out: stay.check_out || addDays(today(), 1),
    room_type: stay.room_type || startRoom?.room_type || types[0] || '', room_id: stay.room_id || '', rate_plan_id: stay.rate_plan_id || '',
    nightly_rate: stay.id ? stay.nightly_rate : '', deposit_due: stay.deposit_due || '', notes: stay.notes || ''
  });
  const set = (key: string, value: any) => setForm((f: any) => ({ ...f, [key]: value }));
  const plans = (data?.rate_plans || []).filter((p: any) => p.is_active && p.room_type === form.room_type);
  const roomsOfType = (data?.rooms || []).filter((r: any) => r.is_active && r.room_type === form.room_type);
  const nights = Math.max(0, Math.round((Date.parse(form.check_out) - Date.parse(form.check_in)) / 86400000));
  const rate = form.nightly_rate !== '' ? Number(form.nightly_rate) : Number(plans.find((p: any) => p.id === form.rate_plan_id)?.nightly_rate ?? plans[0]?.nightly_rate ?? 0);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const p_data = { ...form, room_id: form.room_id || null, rate_plan_id: form.rate_plan_id || null };
        const saved = propId
          ? await rpc('scheduler', 'hotel_chain_save_reservation', { p_id: stay.id || null, p_property: propId, p_data })
          : await rpc('scheduler', 'hotel_save_reservation', { p_id: stay.id || null, p_data });
        toast.success(stay.id ? 'Stay saved' : `Booked: ${saved.guest_name}`, { detail: `Room ${saved.room_number} · ${saved.nights} night${saved.nights === 1 ? '' : 's'}` });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={stay.id ? `Edit stay #${stay.number}` : 'New stay'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          {properties.length > 0 && (
            <label style={{ gridColumn: '1 / -1' }}>Property
              <select value={propId} disabled={!!stay.id && !!stay.property_id} onChange={(e) => {
                const next = e.target.value;
                const t = (all?.rooms || []).find((r: any) => r.property_id === next && r.is_active)?.room_type || '';
                setPropId(next);
                setForm((f: any) => ({ ...f, room_type: t, room_id: '', rate_plan_id: '' }));
              }}>
                {properties.filter((p) => p.is_active).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
              </select>
            </label>
          )}
          <label style={{ gridColumn: '1 / -1' }}>Guest name<input required maxLength={200} value={form.guest_name} onChange={(e) => set('guest_name', e.target.value)} /></label>
          <label>Email<input type="email" maxLength={254} value={form.guest_email} onChange={(e) => set('guest_email', e.target.value)} /></label>
          <label>Phone<input maxLength={40} value={form.guest_phone} onChange={(e) => set('guest_phone', e.target.value)} /></label>
          <label>Arrive<input type="date" required value={form.check_in} onChange={(e) => set('check_in', e.target.value)} /></label>
          <label>Leave<input type="date" required min={addDays(form.check_in, 1)} value={form.check_out} onChange={(e) => set('check_out', e.target.value)} /></label>
          <label>Room type
            <select value={form.room_type} onChange={(e) => setForm((f: any) => ({ ...f, room_type: e.target.value, room_id: '', rate_plan_id: '' }))}>
              {types.map((t) => <option key={t}>{t}</option>)}
            </select>
          </label>
          <label>Room
            <select value={form.room_id} onChange={(e) => set('room_id', e.target.value)}>
              <option value="">First free room</option>
              {roomsOfType.map((r: any) => <option key={r.id} value={r.id}>{r.number}</option>)}
            </select>
          </label>
          <label>Rate
            <select value={form.rate_plan_id} onChange={(e) => set('rate_plan_id', e.target.value)}>
              <option value="">{plans.length ? 'Cheapest rate' : 'No rate yet'}</option>
              {plans.map((p: any) => <option key={p.id} value={p.id}>{p.name} · {money(p.nightly_rate)}</option>)}
            </select>
          </label>
          <label>Price per night<input type="number" min="0" step="0.01" placeholder="From the rate" value={form.nightly_rate} onChange={(e) => set('nightly_rate', e.target.value)} /></label>
          <label>Guests<input type="number" min={1} max={50} value={form.adults} onChange={(e) => set('adults', e.target.value)} /></label>
          <label>Deposit to ask for<input type="number" min="0" step="0.01" placeholder="None" value={form.deposit_due} onChange={(e) => set('deposit_due', e.target.value)} /></label>
        </div>
        <label style={{ marginTop: 14 }}>Notes<textarea rows={2} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} placeholder="Late arrival, cot needed" /></label>
        <p className="muted">{nights} night{nights === 1 ? '' : 's'} · about {money(rate * nights)}</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button disabled={busy} className="primary">{stay.id ? 'Save' : 'Book'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function RoomForm({ room, properties, property, onClose, onSaved }: { room: any; properties: any[]; property: string; onClose: () => void; onSaved: () => void }) {
  const { busy, run } = useSubmit();
  const [error, setError] = useState('');
  const [propId, setPropId] = useState<string>(room.id ? room.property_id || '' : property || properties[0]?.id || '');
  const [form, setForm] = useState<any>({ number: room.number || '', room_type: room.room_type || '', floor: room.floor || '', max_guests: room.max_guests || 2, is_active: room.is_active ?? true, notes: room.notes || '' });
  const set = (key: string, value: any) => setForm((f: any) => ({ ...f, [key]: value }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        if (properties.length) await rpc('scheduler', 'hotel_chain_save_room', { p_id: room.id || null, p_property: propId || null, p_data: form });
        else await rpc('scheduler', 'hotel_save_room', { p_id: room.id || null, p_data: form });
        toast.success(room.id ? 'Room saved' : `Room ${form.number} added`);
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={room.id ? `Edit room ${room.number}` : 'Add a room'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          {properties.length > 0 && (
            <label style={{ gridColumn: '1 / -1' }}>Property
              <select value={propId} onChange={(e) => setPropId(e.target.value)}>
                <option value="">Not in a property</option>
                {properties.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
              </select>
            </label>
          )}
          <label>Room number<input required maxLength={40} value={form.number} onChange={(e) => set('number', e.target.value)} placeholder="101" /></label>
          <label>Type<input required maxLength={60} value={form.room_type} onChange={(e) => set('room_type', e.target.value)} placeholder="Double" /></label>
          <label>Floor<input maxLength={20} value={form.floor} onChange={(e) => set('floor', e.target.value)} /></label>
          <label>Sleeps<input type="number" min={1} max={50} value={form.max_guests} onChange={(e) => set('max_guests', e.target.value)} /></label>
        </div>
        {room.id && <label className="check" style={{ marginTop: 12 }}><input type="checkbox" checked={form.is_active} onChange={(e) => set('is_active', e.target.checked)} /> In use (untick while it's out of service)</label>}
        {error && <p className="error">{error}</p>}
        <div className="form-actions"><button disabled={busy} className="primary">Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function PlanForm({ plan, properties, types, onClose, onSaved }: { plan: any; properties: any[]; types: string[]; onClose: () => void; onSaved: () => void }) {
  const { busy, run } = useSubmit();
  const [error, setError] = useState('');
  const [propId, setPropId] = useState<string>(plan.property_id || '');
  const [form, setForm] = useState<any>({ name: plan.name || 'Room only', room_type: plan.room_type || types[0] || '', nightly_rate: plan.nightly_rate ?? '', includes: plan.includes || '', is_active: plan.is_active ?? true });
  const set = (key: string, value: any) => setForm((f: any) => ({ ...f, [key]: value }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        if (properties.length) await rpc('scheduler', 'hotel_chain_save_rate_plan', { p_id: plan.id || null, p_property: propId || null, p_data: form });
        else await rpc('scheduler', 'hotel_save_rate_plan', { p_id: plan.id || null, p_data: form });
        toast.success('Rate saved');
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={plan.id ? `Edit ${plan.name}` : 'Add a rate'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={80} value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          {properties.length > 0 && (
            <label>Sold at
              <select value={propId} onChange={(e) => setPropId(e.target.value)}>
                <option value="">All properties (central rate)</option>
                {properties.map((p) => <option key={p.id} value={p.id}>{p.name} only</option>)}
              </select>
            </label>
          )}
          <label>Room type<select value={form.room_type} onChange={(e) => set('room_type', e.target.value)}>{types.map((t) => <option key={t}>{t}</option>)}</select></label>
          <label>Price per night<input type="number" required min="0" step="0.01" value={form.nightly_rate} onChange={(e) => set('nightly_rate', e.target.value)} /></label>
          <label>Includes<input maxLength={200} value={form.includes} onChange={(e) => set('includes', e.target.value)} placeholder="Breakfast for two" /></label>
        </div>
        {plan.id && <label className="check" style={{ marginTop: 12 }}><input type="checkbox" checked={form.is_active} onChange={(e) => set('is_active', e.target.checked)} /> Offer this rate</label>}
        {error && <p className="error">{error}</p>}
        <div className="form-actions"><button disabled={busy} className="primary">Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function ChannelForm({ channel, onClose, onSaved }: { channel: any; onClose: () => void; onSaved: () => void }) {
  const { busy, run } = useSubmit();
  const [error, setError] = useState('');
  const [form, setForm] = useState<any>({ kind: channel.kind || 'booking_com', name: channel.name || '', property_id: channel.property_id || '', is_active: channel.is_active ?? true, new_token: false });
  const set = (key: string, value: any) => setForm((f: any) => ({ ...f, [key]: value }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('scheduler', 'hotel_save_channel', { p_id: channel.id || null, p_data: form });
        toast.success(channel.id ? 'Channel saved' : `${form.name} added`, { detail: 'Copy its webhook address from the Channels tab' });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={channel.id ? `Edit ${channel.name}` : 'Add a channel'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          {!channel.id && (
            <label>Channel<select value={form.kind} onChange={(e) => setForm((f: any) => ({ ...f, kind: e.target.value, name: KINDS[e.target.value] }))}>
              {Object.entries(KINDS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select></label>
          )}
          <label>Name<input required maxLength={80} value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>Your property ID on the channel<input maxLength={60} value={form.property_id} onChange={(e) => set('property_id', e.target.value)} placeholder="Optional" /></label>
        </div>
        {channel.id && (
          <>
            <label className="check" style={{ marginTop: 12 }}><input type="checkbox" checked={form.is_active} onChange={(e) => set('is_active', e.target.checked)} /> Take bookings from this channel</label>
            <label className="check"><input type="checkbox" checked={form.new_token} onChange={(e) => set('new_token', e.target.checked)} /> Make a new webhook address (the old one stops working)</label>
          </>
        )}
        {error && <p className="error">{error}</p>}
        <div className="form-actions"><button disabled={busy} className="primary">Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

// Column names vary by extranet export, so a few common spellings are accepted
const COLUMNS: Record<string, string[]> = {
  external_ref: ['reservation_id', 'reservation number', 'book number', 'booking number', 'confirmation number', 'itinerary', 'reference', 'id'],
  guest_name: ['guest_name', 'guest name', 'booker name', 'guest', 'name'],
  guest_email: ['guest_email', 'email', 'booker email'],
  guest_phone: ['guest_phone', 'phone', 'phone number'],
  check_in: ['check_in', 'check-in', 'arrival', 'check in'],
  check_out: ['check_out', 'check-out', 'departure', 'check out'],
  room_type: ['room_type', 'room type', 'unit type', 'room'],
  nightly_rate: ['nightly_rate', 'rate', 'price per night'],
  adults: ['adults', 'persons', 'guests'],
  status: ['status']
};

function ImportForm({ channel, onClose, onDone }: { channel: any; onClose: () => void; onDone: () => void }) {
  const { busy, run } = useSubmit();
  const [rows, setRows] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [results, setResults] = useState<any[] | null>(null);

  const read = async (file: File) => {
    setError('');
    const table = parseCsv(await file.text()) as string[][];
    if (table.length < 2) { setError('That file has no bookings'); return; }
    const head = table[0].map((h) => h.trim().toLowerCase());
    const idx = (key: string) => head.findIndex((h) => COLUMNS[key].includes(h));
    const map = Object.fromEntries(Object.keys(COLUMNS).map((k) => [k, idx(k)]));
    if (map.external_ref < 0 || map.check_in < 0 || map.check_out < 0) { setError('The file needs columns for the reservation number, arrival and departure'); return; }
    const toDate = (v: string) => { const d = new Date(v); return isNaN(d.getTime()) ? v : d.toISOString().slice(0, 10); };
    setRows(table.slice(1).filter((r) => r.some((c) => c.trim())).map((r) => {
      const row: any = {};
      for (const [k, i] of Object.entries(map)) if (i >= 0 && r[i] !== undefined && r[i] !== '') row[k] = r[i].trim();
      if (row.check_in) row.check_in = toDate(row.check_in);
      if (row.check_out) row.check_out = toDate(row.check_out);
      if (row.nightly_rate) row.nightly_rate = row.nightly_rate.replace(/[^0-9.]/g, '');
      if (row.status && /cancel/i.test(row.status)) row.status = 'cancelled';
      else delete row.status;
      return row;
    }));
  };

  const submit = () => run(async () => {
    try {
      const out = await rpc<any[]>('scheduler', 'hotel_import', { p_channel: channel.id, p_rows: rows });
      setResults(out);
      const made = out.filter((r) => r.outcome === 'created').length;
      toast.success(`${made} new booking${made === 1 ? '' : 's'} from ${channel.name}`, { detail: `${out.length} rows read` });
    } catch (err: any) { setError(err.message); }
  });

  return (
    <Modal title={`Import bookings from ${channel.name}`} onClose={results ? onDone : onClose}>
      {!results ? (
        <div className="stack">
          <p className="muted">Export reservations from the channel as CSV and pick the file. Bookings you already have are skipped, changed dates are updated and cancellations free the room.</p>
          <input type="file" accept=".csv,text/csv" onChange={(e) => e.target.files?.[0] && read(e.target.files[0])} />
          {rows && <p>{rows.length} bookings found. The first is {rows[0]?.guest_name || 'unnamed'}, {rows[0]?.check_in} to {rows[0]?.check_out}.</p>}
          {error && <p className="error">{error}</p>}
          <div className="form-actions">
            <button className="primary" disabled={busy || !rows?.length} onClick={submit}>Import {rows?.length || ''} bookings</button>
            <button type="button" onClick={onClose}>Cancel</button>
          </div>
        </div>
      ) : (
        <div className="stack">
          <div className="table-wrap"><table>
            <thead><tr><th>Reference</th><th>Result</th><th>Note</th></tr></thead>
            <tbody>{results.map((r, i) => <tr key={i}><td>{r.reference}</td><td>{r.outcome}{r.reservation ? ` (#${r.reservation})` : ''}</td><td className="muted">{r.message}</td></tr>)}</tbody>
          </table></div>
          <div className="form-actions"><button className="primary" onClick={onDone}>Done</button></div>
        </div>
      )}
    </Modal>
  );
}
