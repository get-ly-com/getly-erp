import { CSSProperties, FormEvent, useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import { addDays, timeZone } from '@/components/HrWork';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/spaces.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Rooms and desks: everyone books meeting rooms, desks, parking and phone booths for a day; managers set up the spaces.
// The database stops double booking, bookings in the past and bookings further ahead than the rules allow.
export default function Spaces() {
  return <AppShell><SpacesApp /></AppShell>;
}

type Warning = { kind: string; detail: string };
type Tab = 'day' | 'desks' | 'mine' | 'spaces';

const KINDS: Record<string, { one: string; many: string }> = {
  room: { one: 'Meeting room', many: 'Meeting rooms' },
  desk: { one: 'Desk', many: 'Desks' },
  parking: { one: 'Parking space', many: 'Parking' },
  booth: { one: 'Phone booth', many: 'Phone booths' },
};
const FEATURES = ['Screen', 'Video', 'Whiteboard', 'Standing desk', 'Speakerphone', 'Dual monitors', 'EV charger', 'Accessible'];
const DAYS = [[1, 'Mon'], [2, 'Tue'], [3, 'Wed'], [4, 'Thu'], [5, 'Fri'], [6, 'Sat'], [7, 'Sun']] as const;

const toMin = (t: string) => (t ? Number(t.slice(0, 2)) * 60 + Number(t.slice(3, 5)) : 0);
const fromMin = (m: number) => `${String(Math.floor(m / 60)).padStart(2, '0')}:${String(m % 60).padStart(2, '0')}`;
const isoDow = (iso: string) => { const d = new Date(`${iso}T00:00:00`).getDay(); return d === 0 ? 7 : d; };
const dayText = (iso: string, opts: Intl.DateTimeFormatOptions = { weekday: 'long', day: 'numeric', month: 'long' }) =>
  new Date(`${iso}T00:00:00`).toLocaleDateString(undefined, opts);
const timeText = (b: any) => (b.all_day ? 'All day' : `${b.start} to ${b.end}`);
const whereText = (sp: any) => [sp.location, sp.floor ? `floor ${sp.floor}` : ''].filter(Boolean).join(', ');

function SpacesApp() {
  const [date, setDate] = useState('');
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('day');
  const [kind, setKind] = useState('meet');
  const [booking, setBooking] = useState<any>(null);
  const [space, setSpace] = useState<any>(null);
  const [rules, setRules] = useState(false);
  const { busy, run } = useSubmit();
  const latest = useRef(0);

  const load = async (day = date) => {
    const ticket = ++latest.current;
    try {
      const result = await rpc('hr', 'spaces_overview', { p_date: day || null });
      if (ticket !== latest.current) return;
      setData(result);
      if (!day) setDate(result.date);
      setError('');
    } catch (err: any) {
      if (ticket === latest.current) setError(err.message);
    }
  };
  useEffect(() => { load(date); }, [date]);

  const act = (work: () => Promise<any>, done?: (result: any) => void) => run(async () => {
    try {
      const result = await work();
      await load();
      done?.(result);
      return true;
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
      await load();
      return false;
    }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Rooms and desks</h1>
        <p className="muted">Book a meeting room, a desk, a parking space or a phone booth. A space can only be booked once at a time.</p>
      </div>
      {data && (
        <div className="row-actions">
          {data.role === 'manager' && <button className="always" onClick={() => setRules(true)}><Icon name="settings" size={15} /> Booking rules</button>}
          {data.spaces.some((x: any) => x.can_book) && <button className="primary always" onClick={() => setBooking(blankBooking(data, date))}><Icon name="plus" size={15} /> Book a space</button>}
        </div>
      )}
    </div>
  );

  if (!data) return <div className="stack"><HrNav />{head}{error ? <ErrorNotice title="Rooms and desks didn’t load" message={error} onRetry={() => load()} /> : <><SkeletonStats count={3} /><SkeletonTable rows={5} columns={6} /></>}</div>;

  const manager = data.role === 'manager';
  const stats = data.stats;
  const spaces: any[] = data.spaces;
  const bookable = spaces.filter((x) => x.active);
  const bookings: any[] = data.bookings;
  const mine: any[] = data.my_bookings;
  const isToday = date === data.today;
  const browserTz = timeZone();

  const cancel = async (b: any) => {
    const who = b.is_mine ? 'your' : `${b.name}’s`;
    if (!(await confirmDialog(`Cancel ${who} booking of ${b.space}, ${dayText(b.date, { weekday: 'short', day: 'numeric', month: 'short' })}, ${timeText(b).toLowerCase()}?`))) return;
    act(() => rpc('hr', 'space_booking_cancel', { p_id: b.id }), () => { setBooking(null); toast.success('Booking cancelled', { detail: b.space }); });
  };
  const checkIn = (b: any) => act(() => rpc('hr', 'space_booking_check_in', { p_id: b.id }), () => toast.success('Checked in', { detail: `${b.space}, ${timeText(b).toLowerCase()}` }));
  const openBooking = (b: any) => setBooking({
    id: b.id, space_id: b.space_id, date: b.date, all_day: b.all_day, start: b.all_day ? '09:00' : b.start, end: b.all_day ? '17:00' : (b.end === '24:00' ? '00:00' : b.end),
    title: b.title || '', attendees: b.attendees, user_id: b.user_id, _view: b,
  });

  return (
    <div className="stack">
      <HrNav />
      {head}
      {error && <ErrorNotice message={error} onRetry={() => load()} />}

      <div className="stats">
        <div className="card"><div className="stat-label">Bookings today</div><div className="stat-value">{stats.bookings_today}</div></div>
        <div className="card"><div className="stat-label">Desks free today</div><div className="stat-value">{stats.desks_free_today}</div><div className="muted">of {stats.desks_total} {stats.desks_total === 1 ? 'desk' : 'desks'}</div></div>
        <div className="card"><div className="stat-label">Rooms in use now</div><div className="stat-value">{stats.rooms_in_use_now}</div><div className="muted">of {stats.rooms_total} rooms and booths</div></div>
      </div>

      {manager && data.settings.time_zone === 'UTC' && browserTz !== 'UTC' && (
        <p className="notice" role="status">Times use UTC. If your office is in {browserTz}, set the time zone in <button type="button" className="link" onClick={() => setRules(true)}>Booking rules</button> so today and the past are right.</p>
      )}

      <div className="tabs" role="tablist">
        <button role="tab" aria-selected={tab === 'day'} className={tab === 'day' ? 'active' : ''} onClick={() => setTab('day')}>Day view</button>
        <button role="tab" aria-selected={tab === 'desks'} className={tab === 'desks' ? 'active' : ''} onClick={() => setTab('desks')}>Desks</button>
        <button role="tab" aria-selected={tab === 'mine'} className={tab === 'mine' ? 'active' : ''} onClick={() => setTab('mine')}>My bookings{mine.length ? ` (${mine.length})` : ''}</button>
        {manager && <button role="tab" aria-selected={tab === 'spaces'} className={tab === 'spaces' ? 'active' : ''} onClick={() => setTab('spaces')}>Spaces</button>}
      </div>

      {(tab === 'day' || tab === 'desks') && (
        <div className={s.bar}>
          <div className={s.dayNav}>
            <button className="icon-button always" aria-label="Previous day" onClick={() => setDate(addDays(date, -1))}><Icon name="chevron-left" /></button>
            <span className={s.dayLabel}>{dayText(date, { weekday: 'short', day: 'numeric', month: 'short' })}</span>
            <button className="icon-button always" aria-label="Next day" onClick={() => setDate(addDays(date, 1))}><Icon name="chevron-right" /></button>
            <input type="date" aria-label="Pick a day" value={date} onChange={(e) => e.target.value && setDate(e.target.value)} />
            {!isToday && <button className="ghost small always" onClick={() => setDate(data.today)}>Today</button>}
          </div>
          {tab === 'day' && (
            <label className="small" style={{ display: 'flex', gap: 8, alignItems: 'center' }}>Show
              <select value={kind} onChange={(e) => setKind(e.target.value)} style={{ width: 'auto' }}>
                <option value="meet">Rooms and booths</option>
                <option value="all">All spaces</option>
                {Object.entries(KINDS).map(([k, v]) => <option key={k} value={k}>{v.many}</option>)}
              </select>
            </label>
          )}
        </div>
      )}
      {(tab === 'day' || tab === 'desks') && date > data.last_bookable && (
        <p className="muted small">Bookings open {data.settings.max_days_ahead} days ahead, so this day can be booked from {dayText(addDays(date, -data.settings.max_days_ahead), { day: 'numeric', month: 'short' })}.</p>
      )}

      {tab === 'day' && (
        <DayGrid data={data} date={date} kind={kind} busy={busy}
          onSlot={(sp, start) => setBooking(slotBooking(data, sp, date, start))}
          onOpen={openBooking} onAdd={() => { setTab('spaces'); setSpace(blankSpace); }} />
      )}

      {tab === 'desks' && <DeskList data={data} date={date} busy={busy} onBook={(sp) => setBooking({ ...blankBooking(data, date), space_id: sp.id, all_day: true })} onCancel={cancel} onCheckIn={checkIn} onAdd={() => { setTab('spaces'); setSpace({ ...blankSpace, kind: 'desk', capacity: 1 }); }} />}

      {tab === 'mine' && (
        <div className="card">
          {mine.length === 0 ? (
            <EmptyState compact icon="meetings" title="No upcoming bookings" line="Book a room or a desk and it shows here, with check-in on the day." />
          ) : (
            <ul className={s.list}>
              {mine.map((b) => (
                <li key={b.id} className={`${s.item} ${s.mineItem}`}>
                  <span className={s.itemText}>
                    <strong>{b.space}{b.title ? `: ${b.title}` : ''}</strong>
                    <span className="muted small">{dayText(b.date, { weekday: 'short', day: 'numeric', month: 'short' })}, {timeText(b).toLowerCase()}{b.where ? ` · ${b.where}` : ''}{b.kind === 'room' || b.kind === 'booth' ? ` · ${b.attendees} of ${b.capacity}` : ''}</span>
                    {b.over_capacity && <span className={s.warnLine}><Icon name="warn" size={13} />More people than the space holds</span>}
                  </span>
                  <span className="row-actions">
                    <StatusBadge b={b} />
                    {b.can_check_in && <button className="small primary always" disabled={busy} onClick={() => checkIn(b)}><Icon name="check" size={14} /> Check in</button>}
                    {b.can_change && <button className="small always" disabled={busy} onClick={() => openBooking(b)}>Change</button>}
                    {b.can_cancel && <button className="small always" disabled={busy} onClick={() => cancel(b)}>Cancel</button>}
                  </span>
                </li>
              ))}
            </ul>
          )}
          <p className={s.hint}>Check in from 15 minutes before the start. {data.settings.checkin_grace_minutes > 0 ? `A booking not checked in ${data.settings.checkin_grace_minutes} minutes after it starts shows as a no-show.` : ''}</p>
        </div>
      )}

      {tab === 'spaces' && manager && <SpaceTable data={data} onEdit={(x) => setSpace(spaceForm(x))} onAdd={() => setSpace(blankSpace)} />}

      {booking && (
        <BookingDrawer booking={booking} data={data} spaces={bookable} busy={busy} onClose={() => setBooking(null)}
          onCancel={booking._view?.can_cancel ? () => cancel(booking._view) : undefined}
          onSave={(form) => act(() => rpc('hr', 'space_booking_save', { p_data: form }), (result) => {
            setBooking(null);
            const sp = spaces.find((x) => x.id === form.space_id);
            const warnings: Warning[] = result?.warnings || [];
            const title = form.id ? 'Booking changed' : 'Booked';
            const detail = `${sp?.name || 'Space'}, ${dayText(form.date, { weekday: 'short', day: 'numeric', month: 'short' })}, ${form.all_day ? 'all day' : `${form.start} to ${form.end}`}`;
            if (warnings.length) toast.info(`${title}, with a warning`, { detail: `${detail}. ${warnings.map((w) => w.detail).join('. ')}.` });
            else toast.success(title, { detail });
            if (form.date !== date) setDate(form.date);
          })} />
      )}
      {space && manager && (
        <SpaceDrawer space={space} data={data} busy={busy} onClose={() => setSpace(null)}
          onSave={(form) => act(() => rpc('hr', 'space_save', { p_data: form }), () => { setSpace(null); toast.success(form.id ? 'Space saved' : 'Space added', { detail: form.name }); })}
          onDelete={(x) => act(() => rpc('hr', 'space_delete', { p_id: x.id }), () => { setSpace(null); toast.success('Space deleted', { detail: x.name }); })} />
      )}
      {rules && manager && <RulesDrawer data={data} busy={busy} act={act} onClose={() => setRules(false)} />}
    </div>
  );
}

function StatusBadge({ b }: { b: any }) {
  if (b.status === 'checked_in') return <span className="badge attended">Checked in</span>;
  if (b.no_show) return <span className="badge no_show">No-show</span>;
  if (b.in_progress) return <span className="badge in_progress">Now</span>;
  return <span className="badge booked">Booked</span>;
}

const blankBooking = (data: any, date: string) => {
  const first = data.spaces.find((x: any) => x.can_book);
  const day = date && date >= data.today ? date : data.today;
  return { space_id: first?.id || '', date: day, all_day: first ? first.kind === 'desk' || first.kind === 'parking' : false, start: '09:00', end: '10:00', title: '', attendees: 1, user_id: data.me };
};

const slotBooking = (data: any, sp: any, date: string, start: number) => {
  const close = toMin(sp.closes_at);
  const taken = data.bookings.filter((b: any) => b.space_id === sp.id).map((b: any) => (b.all_day ? 0 : toMin(b.start))).filter((m: number) => m > start);
  const limit = Math.min(close, ...taken);
  const end = Math.min(start + 60, limit);
  const allDay = (sp.kind === 'desk' || sp.kind === 'parking') && !data.bookings.some((b: any) => b.space_id === sp.id);
  return { space_id: sp.id, date, all_day: allDay, start: fromMin(start), end: end >= 1440 ? '00:00' : fromMin(end), title: '', attendees: 1, user_id: data.me };
};

function DayGrid({ data, date, kind, busy, onSlot, onOpen, onAdd }: {
  data: any; date: string; kind: string; busy: boolean; onSlot: (sp: any, start: number) => void; onOpen: (b: any) => void; onAdd: () => void;
}) {
  const shown = data.spaces.filter((x: any) => x.active && (kind === 'all' || (kind === 'meet' ? x.kind === 'room' || x.kind === 'booth' : x.kind === kind)));
  if (data.spaces.length === 0) {
    return <div className="card"><EmptyState icon="company" title="No spaces yet" line={data.role === 'manager' ? 'Add your meeting rooms, desks, parking and phone booths, then people can book them here.' : 'An owner or admin adds rooms and desks here first.'} action={data.role === 'manager' ? { label: 'Add a space', onClick: onAdd } : undefined} /></div>;
  }
  if (shown.length === 0) return <div className="card"><EmptyState compact icon="company" title="Nothing of this kind" line="Pick another kind of space above." /></div>;

  const from = Math.floor(Math.min(...shown.map((x: any) => toMin(x.opens_at))) / 60) * 60;
  const to = Math.ceil(Math.max(...shown.map((x: any) => toMin(x.closes_at))) / 60) * 60;
  const total = Math.max(60, to - from);
  const slots = Array.from({ length: total / 30 }, (_, i) => from + i * 30);
  const hours = Array.from({ length: total / 60 }, (_, i) => from + i * 60);
  const nowMin = date === data.today ? toMin(data.now.slice(11, 16)) : -1;
  const pastDay = date < data.today;
  const tooFar = date > data.last_bookable;
  const pct = (m: number) => `${((Math.max(from, Math.min(to, m)) - from) / total) * 100}%`;

  return (
    <>
      <div className={`card ${s.gridWrap}`}>
        <div className={s.grid}>
          <div className={`${s.headCell} ${s.hour}`} style={{ borderLeft: 0 }}>Space</div>
          <div className={s.hours} style={{ '--cols': hours.length } as CSSProperties}>
            {hours.map((h) => <span key={h} className={s.hour}>{fromMin(h)}</span>)}
          </div>
          {shown.map((sp: any) => {
            const open = toMin(sp.opens_at);
            const close = toMin(sp.closes_at);
            const mine = data.bookings.filter((b: any) => b.space_id === sp.id);
            const openDay = sp.open_on_date;
            return (
              <div key={sp.id} style={{ display: 'contents' }}>
                <div className={s.space}>
                  <strong title={sp.name}>{sp.name}</strong>
                  <span className={s.sub}>{[KINDS[sp.kind]?.one, sp.kind === 'room' || sp.kind === 'booth' ? `${sp.capacity} ${sp.capacity === 1 ? 'seat' : 'seats'}` : '', whereText(sp)].filter(Boolean).join(' · ')}</span>
                  {!openDay && <span className={s.sub}>Closed this day</span>}
                  {sp.department && <span className={s.sub}>{sp.department} team only</span>}
                </div>
                <div className={s.track} style={{ '--slots': slots.length } as CSSProperties}>
                  {slots.map((m) => {
                    const inHours = openDay && m >= open && m + 30 <= close;
                    const taken = mine.some((b: any) => (b.all_day ? true : toMin(b.start) < m + 30 && toMin(b.end) > m));
                    const past = pastDay || (nowMin >= 0 && m + 30 <= nowMin);
                    const canClick = inHours && !taken && !past && !tooFar && sp.can_book && !busy;
                    const label = `${sp.name}, ${fromMin(m)} to ${fromMin(m + 30)}`;
                    return (
                      <button key={m} type="button" className={`${s.slot} ${!inHours ? s.closed : ''} always`} disabled={!canClick}
                        aria-label={canClick ? `Book ${label}` : `${label}, not available`} title={canClick ? `Book from ${fromMin(m)}` : undefined}
                        onClick={() => onSlot(sp, Math.max(m, nowMin > m ? Math.ceil(nowMin / 5) * 5 : m))} />
                    );
                  })}
                  {mine.map((b: any) => {
                    const st = b.all_day ? Math.max(from, open) : toMin(b.start);
                    const en = b.all_day ? Math.min(to, close) : toMin(b.end);
                    const cls = `${s.booking} ${b.is_mine ? s.mine : ''} ${b.status === 'checked_in' ? s.checkedIn : ''} ${b.no_show ? s.noShow : ''} always`;
                    const style = { left: pct(st), width: `calc(${pct(en)} - ${pct(st)})` } as CSSProperties;
                    const tip = [timeText(b), b.name, b.title, b.status === 'checked_in' ? 'Checked in' : b.no_show ? 'Not checked in (no-show)' : '', b.over_capacity ? `${b.attendees} people, holds ${b.capacity}` : ''].filter(Boolean).join('\n');
                    const body = (
                      <>
                        <strong>{b.title || b.name}</strong>
                        <span>{b.all_day ? 'All day' : `${b.start}–${b.end}`}{b.title ? ` · ${b.name}` : ''}</span>
                        {b.over_capacity && <span className={s.over}>{b.attendees} people, holds {b.capacity}</span>}
                      </>
                    );
                    return b.is_mine || b.can_cancel
                      ? <button key={b.id} type="button" className={cls} style={style} title={tip} aria-label={`Booking ${b.space} ${timeText(b)} by ${b.name}`} onClick={() => onOpen(b)}>{body}</button>
                      : <div key={b.id} className={cls} style={style} title={tip}>{body}</div>;
                  })}
                  {nowMin > from && nowMin < to && <span className={s.nowLine} style={{ left: pct(nowMin) }} aria-hidden />}
                </div>
              </div>
            );
          })}
        </div>
      </div>
      <div className={s.legend}>
        <span><span className={s.swatch} style={{ background: 'var(--good-soft)' }} />Yours</span>
        <span><span className={s.swatch} style={{ background: 'var(--surface)' }} />Booked</span>
        <span><span className={s.swatch} style={{ background: 'var(--sunken)' }} />Closed, past or not bookable</span>
        <span>Click a free slot to book it.</span>
      </div>
    </>
  );
}

function DeskList({ data, date, busy, onBook, onCancel, onCheckIn, onAdd }: {
  data: any; date: string; busy: boolean; onBook: (sp: any) => void; onCancel: (b: any) => void; onCheckIn: (b: any) => void; onAdd: () => void;
}) {
  const pastDay = date < data.today;
  const tooFar = date > data.last_bookable;
  const groups = (['desk', 'parking'] as const).map((k) => ({ k, items: data.spaces.filter((x: any) => x.active && x.kind === k) })).filter((g) => g.items.length > 0);
  if (groups.length === 0) {
    return <div className="card"><EmptyState icon="company" title="No desks yet" line={data.role === 'manager' ? 'Add hot desks and parking spaces so people can book them by the day.' : 'An owner or admin adds desks here first.'} action={data.role === 'manager' ? { label: 'Add a desk', onClick: onAdd } : undefined} /></div>;
  }
  return (
    <>
      {groups.map((g) => {
        const free = g.items.filter((x: any) => x.open_on_date && !data.bookings.some((b: any) => b.space_id === x.id)).length;
        return (
          <div className="card" key={g.k}>
            <h2 style={{ marginTop: 0 }}>{KINDS[g.k].many} <span className="muted small">{free} of {g.items.length} free</span></h2>
            <ul className={s.deskGrid} style={{ listStyle: 'none', margin: 0, padding: 0 }}>
              {g.items.map((sp: any) => {
                const here = data.bookings.filter((b: any) => b.space_id === sp.id);
                const isFree = sp.open_on_date && here.length === 0;
                const mineHere = here.find((b: any) => b.is_mine);
                return (
                  <li key={sp.id} className={`${s.item} ${mineHere ? s.mineItem : isFree ? s.free : s.taken}`}>
                    <span className={s.itemText}>
                      <strong>{sp.name}</strong>
                      <span className="muted small">{[whereText(sp), sp.department ? `${sp.department} team` : '', ...sp.features].filter(Boolean).join(' · ') || KINDS[sp.kind].one}</span>
                      {!sp.open_on_date && <span className="muted small">Closed this day</span>}
                      {here.map((b: any) => (
                        <span key={b.id} className="small">{b.is_mine ? 'You' : b.name}, {timeText(b).toLowerCase()} <StatusBadge b={b} /></span>
                      ))}
                    </span>
                    <span className="row-actions">
                      {isFree && sp.can_book && !pastDay && !tooFar && <button className="small primary always" disabled={busy} onClick={() => onBook(sp)}>Book</button>}
                      {isFree && !sp.can_book && <span className="muted small">Team only</span>}
                      {mineHere?.can_check_in && <button className="small primary always" disabled={busy} onClick={() => onCheckIn(mineHere)}>Check in</button>}
                      {here.filter((b: any) => b.can_cancel).map((b: any) => <button key={b.id} className="small always" disabled={busy} onClick={() => onCancel(b)}>Cancel{b.is_mine ? '' : ` ${b.name.split(' ')[0]}’s`}</button>)}
                    </span>
                  </li>
                );
              })}
            </ul>
          </div>
        );
      })}
    </>
  );
}

function BookingDrawer({ booking, data, spaces, busy, onClose, onSave, onCancel }: {
  booking: any; data: any; spaces: any[]; busy: boolean; onClose: () => void; onSave: (form: any) => void; onCancel?: () => void;
}) {
  const [form, setForm] = useState<any>(booking);
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const view = booking._view;
  const readOnly = view && !view.can_change;
  const choices = spaces.filter((x) => x.can_book || x.id === booking.space_id);
  const sp = spaces.find((x) => x.id === form.space_id);
  const dayDesk = sp && (sp.kind === 'desk' || sp.kind === 'parking');
  const endMin = form.end === '00:00' ? 1440 : toMin(form.end);
  const openDay = sp ? sp.open_days.includes(isoDow(form.date)) : true;
  const outside = sp && !form.all_day && (toMin(form.start) < toMin(sp.opens_at) || endMin > toMin(sp.closes_at));
  const over = sp && Number(form.attendees) > sp.capacity;
  const tooFar = form.date > data.last_bookable;
  const past = form.date < data.today;

  const submit = (event: FormEvent) => {
    event.preventDefault();
    const { _view, ...rest } = form;
    onSave({ ...rest, all_day: !!(dayDesk && form.all_day), attendees: Number(form.attendees) || 1, user_id: form.user_id || data.me });
  };

  return (
    <Drawer open title={view ? (readOnly ? 'Booking' : 'Change booking') : 'Book a space'} subtitle={dayText(form.date)} onClose={onClose}
      footer={<>
        {onCancel && <button type="button" className="danger" disabled={busy} onClick={onCancel}>Cancel booking</button>}
        <button type="button" onClick={onClose}>Close</button>
        {!readOnly && <button className="primary" form="space-booking" disabled={busy || !form.space_id}>{view ? 'Save booking' : 'Book'}</button>}
      </>}>
      {readOnly ? (
        <dl className="form-grid">
          <div><dt className="muted small">Space</dt><dd>{view.space}</dd></div>
          <div><dt className="muted small">When</dt><dd>{timeText(view)}</dd></div>
          <div><dt className="muted small">Booked for</dt><dd>{view.name}</dd></div>
          <div><dt className="muted small">Status</dt><dd><StatusBadge b={view} /></dd></div>
          {view.title && <div style={{ gridColumn: '1 / -1' }}><dt className="muted small">Title</dt><dd>{view.title}</dd></div>}
        </dl>
      ) : (
        <form id="space-booking" className="form-grid" onSubmit={submit}>
          <label style={{ gridColumn: '1 / -1' }}>Space
            <select required value={form.space_id} onChange={(e) => {
              const next = spaces.find((x) => x.id === e.target.value);
              set({ space_id: e.target.value, all_day: next ? (next.kind === 'desk' || next.kind === 'parking') && form.all_day : false });
            }}>
              {!form.space_id && <option value="">Choose a space</option>}
              {Object.keys(KINDS).map((k) => {
                const group = choices.filter((x) => x.kind === k);
                return group.length ? <optgroup key={k} label={KINDS[k].many}>{group.map((x) => <option key={x.id} value={x.id}>{x.name}{whereText(x) ? ` (${whereText(x)})` : ''}</option>)}</optgroup> : null;
              })}
            </select>
          </label>
          {sp && <p className={s.hint} style={{ gridColumn: '1 / -1' }}>Open {sp.opens_at} to {sp.closes_at}, {DAYS.filter(([n]) => sp.open_days.includes(n)).map(([, d]) => d).join(', ')}{sp.kind === 'room' || sp.kind === 'booth' ? `. Holds ${sp.capacity}.` : '.'}{sp.features.length ? ` ${sp.features.join(', ')}.` : ''}</p>}
          {data.role === 'manager' && (
            <label style={{ gridColumn: '1 / -1' }}>Booked for
              <select value={form.user_id || data.me} onChange={(e) => set({ user_id: e.target.value })}>
                {data.people.map((p: any) => <option key={p.id} value={p.id}>{p.name}{p.is_me ? ' (me)' : ''}</option>)}
              </select>
            </label>
          )}
          <label>Day<input type="date" required min={data.today} max={data.last_bookable} value={form.date} onChange={(e) => set({ date: e.target.value })} /></label>
          {dayDesk ? (
            <label className={s.checks} style={{ alignSelf: 'end' }}><span><input type="checkbox" checked={!!form.all_day} onChange={(e) => set({ all_day: e.target.checked })} /> All day</span></label>
          ) : <span />}
          {!(dayDesk && form.all_day) && (
            <>
              <label>Starts<input type="time" required step={300} value={form.start} onChange={(e) => set({ start: e.target.value })} /></label>
              <label>Ends<input type="time" required step={300} value={form.end} onChange={(e) => set({ end: e.target.value })} /></label>
            </>
          )}
          {(sp?.kind === 'room' || sp?.kind === 'booth') && (
            <>
              <label style={{ gridColumn: '1 / -1' }}>Title<input maxLength={120} placeholder="Weekly team meeting" value={form.title} onChange={(e) => set({ title: e.target.value })} /></label>
              <label>People attending<input type="number" min={1} max={1000} value={form.attendees} onChange={(e) => set({ attendees: e.target.value })} /></label>
            </>
          )}
          <div style={{ gridColumn: '1 / -1', display: 'grid', gap: 4 }}>
            {over && <span className={s.warnLine}><Icon name="warn" size={13} />{form.attendees} people is more than {sp.name} holds ({sp.capacity}). You can still book it.</span>}
            {!openDay && <span className={s.warnLine}><Icon name="warn" size={13} />{sp.name} is closed on {dayText(form.date, { weekday: 'long' })}s.</span>}
            {outside && <span className={s.warnLine}><Icon name="warn" size={13} />Outside opening hours ({sp.opens_at} to {sp.closes_at}).</span>}
            {!(dayDesk && form.all_day) && endMin <= toMin(form.start) && <span className={s.warnLine}><Icon name="warn" size={13} />The end time must be after the start time.</span>}
            {past && <span className={s.warnLine}><Icon name="warn" size={13} />That day has passed.</span>}
            {tooFar && <span className={s.warnLine}><Icon name="warn" size={13} />You can book up to {data.settings.max_days_ahead} days ahead.</span>}
          </div>
        </form>
      )}
    </Drawer>
  );
}

const blankSpace = { name: '', kind: 'room', location: '', floor: '', capacity: 6, features: [] as string[], active: true, department_id: '', opens_at: '08:00', closes_at: '18:00', open_days: [1, 2, 3, 4, 5], notes: '' };
const spaceForm = (x: any) => ({ ...blankSpace, ...x, location: x.location || '', floor: x.floor || '', department_id: x.department_id || '', notes: x.notes || '', closes_at: x.closes_at === '24:00' ? '23:59' : x.closes_at });

function SpaceTable({ data, onEdit, onAdd }: { data: any; onEdit: (x: any) => void; onAdd: () => void }) {
  const list: any[] = data.spaces;
  return (
    <div className="card">
      <div className={s.bar} style={{ marginBottom: 12 }}>
        <h2 style={{ margin: 0 }}>Spaces <span className="muted small">{list.filter((x) => x.active).length} bookable</span></h2>
        <button className="primary always" onClick={onAdd}><Icon name="plus" size={15} /> Add a space</button>
      </div>
      {list.length === 0 ? <EmptyState compact icon="company" title="No spaces yet" line="Add meeting rooms, hot desks, parking spaces and phone booths." action={{ label: 'Add a space', onClick: onAdd }} /> : (
        <div className="table-wrap">
          <table className={s.table}>
            <thead><tr><th>Name</th><th>Kind</th><th>Where</th><th className="num">Capacity</th><th>Features</th><th>Open</th><th>Who can book</th><th>Status</th></tr></thead>
            <tbody>
              {list.map((x) => (
                <tr key={x.id} className={x.active ? '' : s.inactive} style={{ cursor: 'pointer' }} tabIndex={0} onClick={() => onEdit(x)} onKeyDown={(e) => { if (e.key === 'Enter') onEdit(x); }}>
                  <td><strong>{x.name}</strong>{x.upcoming > 0 && <div className="muted small">{x.upcoming} upcoming</div>}</td>
                  <td>{KINDS[x.kind]?.one}</td>
                  <td>{whereText(x) || <span className="muted">Not set</span>}</td>
                  <td className="num">{x.capacity}</td>
                  <td><span className={s.features}>{x.features.length ? x.features.map((f: string) => <span key={f} className="chip">{f}</span>) : <span className="muted">None</span>}</span></td>
                  <td className="small">{x.opens_at} to {x.closes_at}<div className="muted">{DAYS.filter(([n]) => x.open_days.includes(n)).map(([, d]) => d).join(', ')}</div></td>
                  <td>{x.department ? `${x.department} team` : 'Everyone'}</td>
                  <td>{x.active ? <span className="badge active">On</span> : <span className="badge inactive">Off</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}

function SpaceDrawer({ space, data, busy, onClose, onSave, onDelete }: {
  space: any; data: any; busy: boolean; onClose: () => void; onSave: (form: any) => void; onDelete: (x: any) => void;
}) {
  const [form, setForm] = useState<any>(space);
  const [extra, setExtra] = useState('');
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const features: string[] = form.features || [];
  const toggle = (f: string) => set({ features: features.includes(f) ? features.filter((x) => x !== f) : [...features, f] });
  const toggleDay = (n: number) => set({ open_days: form.open_days.includes(n) ? form.open_days.filter((x: number) => x !== n) : [...form.open_days, n].sort() });
  const custom = features.filter((f) => !FEATURES.includes(f));

  const submit = (event: FormEvent) => {
    event.preventDefault();
    const { upcoming, department, open_on_date, can_book, ...rest } = form;
    onSave({ ...rest, capacity: Number(form.capacity) || 1, department_id: form.department_id || null });
  };
  const remove = async () => {
    if (space.upcoming > 0) { toast.info('This space has upcoming bookings', { detail: 'Turn it off instead, or cancel its bookings first.' }); return; }
    if ((await confirmDialog(`Delete ${space.name}? Its past bookings go too. To keep the history, turn it off instead.`))) onDelete(space);
  };

  return (
    <Drawer open title={space.id ? `Change ${space.name}` : 'Add a space'} subtitle="Rooms, desks, parking and phone booths" onClose={onClose}
      footer={<>
        {space.id && <button type="button" className="danger" disabled={busy} onClick={remove}>Delete</button>}
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" form="space-form" disabled={busy}>Save space</button>
      </>}>
      <form id="space-form" className="form-grid" onSubmit={submit}>
        <label style={{ gridColumn: '1 / -1' }}>Name<input required maxLength={80} placeholder="Board room, Desk 12, Bay 3" value={form.name} onChange={(e) => set({ name: e.target.value })} /></label>
        <label>Kind
          <select value={form.kind} onChange={(e) => set({ kind: e.target.value, capacity: e.target.value === 'desk' || e.target.value === 'parking' ? 1 : form.capacity })}>
            {Object.entries(KINDS).map(([k, v]) => <option key={k} value={k}>{v.one}</option>)}
          </select>
        </label>
        <label>Capacity<input type="number" min={1} max={1000} required value={form.capacity} onChange={(e) => set({ capacity: e.target.value })} /></label>
        <label>Location<input maxLength={120} placeholder="Head office" value={form.location} onChange={(e) => set({ location: e.target.value })} /></label>
        <label>Floor<input maxLength={40} placeholder="2" value={form.floor} onChange={(e) => set({ floor: e.target.value })} /></label>
        <fieldset style={{ gridColumn: '1 / -1', border: 0, padding: 0, margin: 0 }}>
          <legend className="small" style={{ fontWeight: 600, marginBottom: 6 }}>Features</legend>
          <div className={s.checks}>
            {[...FEATURES, ...custom].map((f) => <label key={f}><input type="checkbox" checked={features.includes(f)} onChange={() => toggle(f)} />{f}</label>)}
          </div>
          <div style={{ display: 'flex', gap: 8, marginTop: 8 }}>
            <input maxLength={40} placeholder="Another feature" value={extra} onChange={(e) => setExtra(e.target.value)}
              onKeyDown={(e) => { if (e.key === 'Enter') { e.preventDefault(); if (extra.trim()) { set({ features: [...features, extra.trim()] }); setExtra(''); } } }} />
            <button type="button" className="small" onClick={() => { if (extra.trim()) { set({ features: [...features, extra.trim()] }); setExtra(''); } }}>Add</button>
          </div>
        </fieldset>
        <label>Opens<input type="time" required value={form.opens_at} onChange={(e) => set({ opens_at: e.target.value })} /></label>
        <label>Closes<input type="time" required value={form.closes_at} onChange={(e) => set({ closes_at: e.target.value })} /></label>
        <fieldset style={{ gridColumn: '1 / -1', border: 0, padding: 0, margin: 0 }}>
          <legend className="small" style={{ fontWeight: 600, marginBottom: 6 }}>Open on</legend>
          <div className={s.checks}>
            {DAYS.map(([n, d]) => <label key={n}><input type="checkbox" checked={form.open_days.includes(n)} onChange={() => toggleDay(n)} />{d}</label>)}
          </div>
        </fieldset>
        <label style={{ gridColumn: '1 / -1' }}>Who can book
          <select value={form.department_id} onChange={(e) => set({ department_id: e.target.value })}>
            <option value="">Everyone</option>
            {data.departments.map((d: any) => <option key={d.id} value={d.id}>{d.name} team only</option>)}
          </select>
        </label>
        <label style={{ gridColumn: '1 / -1' }}>Notes<textarea rows={2} maxLength={1000} placeholder="Optional, for example where the key is" value={form.notes} onChange={(e) => set({ notes: e.target.value })} /></label>
        <label className={s.checks} style={{ gridColumn: '1 / -1' }}><span><input type="checkbox" checked={!!form.active} onChange={(e) => set({ active: e.target.checked })} /> Open for booking</span></label>
        {form.closes_at <= form.opens_at && <p className={s.warnLine} style={{ gridColumn: '1 / -1' }}><Icon name="warn" size={13} />Closing time must be after opening time.</p>}
        {form.open_days.length === 0 && <p className={s.warnLine} style={{ gridColumn: '1 / -1' }}><Icon name="warn" size={13} />Pick at least one day.</p>}
      </form>
    </Drawer>
  );
}

function RulesDrawer({ data, busy, act, onClose }: { data: any; busy: boolean; act: (work: () => Promise<any>, done?: (r: any) => void) => Promise<any>; onClose: () => void }) {
  const [form, setForm] = useState({
    max_days_ahead: String(data.settings.max_days_ahead), checkin_grace_minutes: String(data.settings.checkin_grace_minutes),
    time_zone: data.settings.time_zone === 'UTC' ? timeZone() : data.settings.time_zone,
  });
  const save = (event: FormEvent) => {
    event.preventDefault();
    act(() => rpc('hr', 'space_settings_save', { p_data: form }), () => { onClose(); toast.success('Booking rules saved'); });
  };
  return (
    <Drawer open title="Booking rules" subtitle="How far ahead people can book, and check-in" onClose={onClose}
      footer={<><button type="button" onClick={onClose}>Cancel</button><button className="primary" form="space-rules" disabled={busy}>Save rules</button></>}>
      <form id="space-rules" className="form-grid" onSubmit={save}>
        <label>Book up to (days ahead)<input type="number" min={1} max={365} required value={form.max_days_ahead} onChange={(e) => setForm({ ...form, max_days_ahead: e.target.value })} /></label>
        <label>No-show after (minutes)<input type="number" min={0} max={240} required value={form.checkin_grace_minutes} onChange={(e) => setForm({ ...form, checkin_grace_minutes: e.target.value })} /></label>
        <label style={{ gridColumn: '1 / -1' }}>Office time zone<input required placeholder="Europe/London" value={form.time_zone} onChange={(e) => setForm({ ...form, time_zone: e.target.value })} /></label>
        <p className={s.hint} style={{ gridColumn: '1 / -1' }}>
          A booking not checked in this many minutes after it starts shows as a no-show. Set 0 to turn this off. The slot stays booked.
          Today, now and the past are worked out in the office time zone.
        </p>
      </form>
    </Drawer>
  );
}
