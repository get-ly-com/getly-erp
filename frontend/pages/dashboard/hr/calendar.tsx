import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/calendar.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Team calendar. One view of what HR already keeps: approved leave, public holidays, birthdays, work anniversaries,
// rota shifts, room bookings, visitors, training due dates, approved overtime and company events. Everything is read
// live from its own table by hr.calendar_overview, which applies the privacy rules: colleagues' leave shows only as
// "Off" (HR and the person see the type), birthdays are day and month only, and anyone can hide theirs.
export default function TeamCalendar() {
  return <AppShell><CalendarApp /></AppShell>;
}

type View = 'month' | 'week' | 'list';
type Item = Record<string, any>;

const SOURCES: [string, string][] = [
  ['leave', 'Leave'], ['holiday', 'Public holidays'], ['event', 'Company events'], ['birthday', 'Birthdays'],
  ['anniversary', 'Work anniversaries'], ['shift', 'Shifts'], ['booking', 'Room bookings'], ['visitor', 'Visitors'],
  ['training', 'Training due'], ['overtime', 'Overtime'],
];
const CATEGORY: Record<string, string> = { event: 'Event', deadline: 'Deadline', closure: 'Closure', social: 'Social', training: 'Training' };
const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
const WEEKDAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const PREF_KEY = 'hr-calendar-prefs';

// Plain dates as YYYY-MM-DD, worked out in UTC so a time zone never shifts a day
const toDate = (iso: string) => new Date(`${iso}T00:00:00Z`);
const iso = (d: Date) => d.toISOString().slice(0, 10);
const addDays = (v: string, n: number) => { const d = toDate(v); d.setUTCDate(d.getUTCDate() + n); return iso(d); };
const isoDow = (v: string) => ((toDate(v).getUTCDay() + 6) % 7) + 1;
const mondayOf = (v: string) => addDays(v, 1 - isoDow(v));
const monthStart = (v: string) => `${v.slice(0, 7)}-01`;
const monthEnd = (v: string) => { const d = toDate(monthStart(v)); d.setUTCMonth(d.getUTCMonth() + 1); d.setUTCDate(0); return iso(d); };
const addMonths = (v: string, n: number) => { const d = toDate(monthStart(v)); d.setUTCMonth(d.getUTCMonth() + n); return iso(d); };
const daysBetween = (a: string, b: string) => Math.round((toDate(b).getTime() - toDate(a).getTime()) / 86400000);
const shortDay = (v: string) => toDate(v).toLocaleDateString(undefined, { weekday: 'short', day: 'numeric', month: 'short', timeZone: 'UTC' });
const dayMonth = (v: string) => toDate(v).toLocaleDateString(undefined, { day: 'numeric', month: 'long', timeZone: 'UTC' });

function rangeFor(view: View, anchor: string) {
  if (view === 'week') { const from = mondayOf(anchor); return { from, to: addDays(from, 6) }; }
  if (view === 'list') return { from: monthStart(anchor), to: monthEnd(anchor) };
  const from = mondayOf(monthStart(anchor));
  return { from, to: addDays(mondayOf(monthEnd(anchor)), 6) };
}

const covers = (it: Item, day: string) => it.start <= day && day <= it.end;
const timeText = (it: Item) => (it.all_day || !it.start_time ? '' : `${it.start_time}${it.end_time ? `–${it.end_time}` : ''}`);
const dateRange = (it: Item) => (it.start === it.end ? formatDate(it.start) : `${formatDate(it.start)} to ${formatDate(it.end)}`);

// What a chip says. Leave shows the person and "Off" (or the type, when the database sent it).
function label(it: Item, showPerson: boolean) {
  if (it.source === 'leave') return `${it.person}: ${it.leave_type || 'Off'}${it.half_day ? ' (half day)' : ''}`;
  if (showPerson && it.person && !it.is_mine && ['shift', 'training', 'overtime', 'booking', 'visitor'].includes(it.source)) return `${it.person}: ${it.title}`;
  return it.title;
}
const toneOf = (it: Item) => (it.source === 'event' && it.category === 'closure' ? s.closure : s[it.source] || '');

function readPrefs(): { view?: View; off?: string[] } {
  try { return JSON.parse(window.localStorage.getItem(PREF_KEY) || '{}') || {}; } catch { return {}; }
}
function savePrefs(p: { view: View; off: string[] }) {
  try { window.localStorage.setItem(PREF_KEY, JSON.stringify(p)); } catch { /* private window: fine */ }
}

function CalendarApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [view, setView] = useState<View>('month');
  const [anchor, setAnchor] = useState('');
  const [dept, setDept] = useState('');
  const [person, setPerson] = useState('');
  const [off, setOff] = useState<string[]>([]);
  const [day, setDay] = useState<string | null>(null);
  const [editing, setEditing] = useState<any>(null);
  const [panel, setPanel] = useState<'' | 'me' | 'subscribe' | 'settings'>('');
  const { busy, run } = useSubmit();

  const [ready, setReady] = useState(false);
  useEffect(() => {
    const p = readPrefs();
    const v: View = p.view && ['month', 'week', 'list'].includes(p.view) ? p.view : 'month';
    setView(v);
    if (Array.isArray(p.off)) setOff(p.off.filter((x) => SOURCES.some(([k]) => k === x)));
    setReady(true);
    load(v);
  }, []);
  useEffect(() => { if (ready) savePrefs({ view, off }); }, [ready, view, off]);

  const load = async (v = view, a = anchor) => {
    try {
      const range = a ? rangeFor(v, a) : null;
      const result = await rpc('hr', 'calendar_overview', range ? { p_from: range.from, p_to: range.to } : {});
      if (!a) {
        // First load: the database's today decides the anchor, then fetch the full visible range
        setAnchor(result.today);
        const full = rangeFor(v, result.today);
        if (full.from !== result.from || full.to !== result.to) return load(v, result.today);
      }
      setData(result);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  const go = (v: View, a: string) => { setView(v); setAnchor(a); load(v, a); };
  const act = (work: () => Promise<any>, done: string) => run(async () => {
    try {
      const result = await work();
      toast.success(done);
      await load();
      return result ?? true;
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
      return false;
    }
  });

  const role = data?.role;
  const hr = role === 'hr';
  const lead = hr || role === 'lead';
  const depts: any[] = data?.departments || [];
  const deptName = (id: string) => depts.find((d) => d.id === id)?.name || '';
  const restDays: number[] = data?.settings?.rest_days || [6, 7];

  const passes = useMemo(() => (it: Item) => {
    if (off.includes(it.source)) return false;
    const companyWide = it.source === 'holiday' || (it.source === 'event' && it.audience === 'everyone');
    if (dept && !companyWide && it.department_id !== dept) return false;
    if (person && !companyWide && !(it.source === 'event') && it.employee_id !== person) return false;
    return true;
  }, [off, dept, person]);

  const items: Item[] = useMemo(() => (data?.items || []).filter(passes), [data, passes]);
  const offFilter = (rows: any[]) => rows.filter((r) => (!dept || r.department_id === dept) && (!person || r.employee_id === person));
  const coverage: any[] = (data?.coverage || []).filter((c: any) => !dept || c.department_id === dept);
  const coveredDays = new Set(coverage.map((c) => c.date));

  const head = (
    <div className="page-head">
      <div>
        <h1>Team calendar</h1>
        <p className="muted">Leave, public holidays, birthdays, shifts, bookings, visitors, training and company events in one place.</p>
      </div>
      {data && (
        <div className="row-actions">
          <button onClick={() => setPanel('me')}>My details</button>
          <button onClick={() => setPanel('subscribe')}><Icon name="external" size={15} /> Subscribe</button>
          {hr && <button onClick={() => setPanel('settings')}><Icon name="settings" size={15} /> Settings</button>}
          {hr && <button className="primary always" onClick={() => setEditing(blankEvent(anchor || data.today))}><Icon name="plus" size={15} /> Add event</button>}
        </div>
      )}
    </div>
  );

  if (!data) return <div className="stack"><HrNav />{head}{error ? <ErrorNotice title="The calendar didn’t load" message={error} onRetry={() => load()} /> : <><SkeletonStats count={3} /><SkeletonTable rows={6} columns={7} /></>}</div>;

  const range = rangeFor(view, anchor);
  const step = (n: number) => go(view, view === 'week' ? addDays(anchor, 7 * n) : addMonths(anchor, n));
  const title = view === 'week'
    ? `${shortDay(range.from)} to ${shortDay(range.to)}`
    : `${MONTHS[Number(anchor.slice(5, 7)) - 1]} ${anchor.slice(0, 4)}`;
  const offToday = offFilter(data.off_today || []);
  const offWeek = offFilter(data.off_week || []);
  const openItem = (it: Item) => {
    if (it.source === 'event' && hr) setEditing(fromEvent(it));
    else setDay(it.start < range.from ? range.from : it.start);
  };

  return (
    <div className="stack">
      <HrNav />
      {head}
      {error && <ErrorNotice message={error} onRetry={() => load()} />}

      <div className={s.glance}>
        <div className="card">
          <div className="stat-label">Off today</div>
          <div className="stat-value">{offToday.length}</div>
          {offToday.length === 0 ? <div className="muted">Everyone is in</div> : (
            <ul>{offToday.slice(0, 6).map((r) => <li key={r.id}><span>{r.person}</span><span>{r.leave_type || 'Off'}{r.half_day ? ', half day' : ''}</span></li>)}</ul>
          )}
          {offToday.length > 6 && <div className="muted small">and {offToday.length - 6} more</div>}
        </div>
        <div className="card">
          <div className="stat-label">Off this week</div>
          <div className="stat-value">{new Set(offWeek.map((r) => r.employee_id)).size}</div>
          {offWeek.length === 0 ? <div className="muted">No leave booked this week</div> : (
            <ul>{offWeek.slice(0, 6).map((r) => <li key={r.id}><span>{r.person}</span><span>{r.start === r.end ? shortDay(r.start) : `${shortDay(r.start)} to ${shortDay(r.end)}`}</span></li>)}</ul>
          )}
          {offWeek.length > 6 && <div className="muted small">and {offWeek.length - 6} more</div>}
        </div>
        {lead && (
          <div className="card">
            <div className="stat-label">Coverage warnings</div>
            <div className="stat-value" style={coverage.length ? { color: 'var(--warn)' } : undefined}>{coverage.length}</div>
            <div className="muted">Days in view with more than {data.settings.coverage_pct}% of a department off</div>
          </div>
        )}
      </div>

      {coverage.length > 0 && (
        <div className={`card ${s.warnings}`} role="status">
          <strong><Icon name="warn" size={15} /> Coverage is low on {plural(new Set(coverage.map((c) => c.date)).size, 'day')}</strong>
          <ul>
            {coverage.slice(0, 8).map((c) => (
              <li key={`${c.date}-${c.department_id}`}>
                {shortDay(c.date)}: {c.department}, {c.off} of {c.headcount} off ({c.pct}%){c.people?.length ? `. ${c.people.join(', ')}` : ''}
              </li>
            ))}
          </ul>
          {coverage.length > 8 && <p className="muted small" style={{ margin: '4px 0 0' }}>and {coverage.length - 8} more. Filter by department to see them.</p>}
        </div>
      )}

      <div className={s.bar}>
        <div className={s.nav}>
          <button className="small" aria-label="Previous" onClick={() => step(-1)}><Icon name="chevron-left" size={15} /></button>
          <button className="small" onClick={() => go(view, data.today)}>Today</button>
          <button className="small" aria-label="Next" onClick={() => step(1)}><Icon name="chevron-right" size={15} /></button>
          <h2>{title}</h2>
        </div>
        <div className="tabs" role="tablist" style={{ margin: 0 }}>
          {(['month', 'week', 'list'] as View[]).map((v) => (
            <button key={v} role="tab" aria-selected={view === v} className={view === v ? 'active' : ''} onClick={() => go(v, anchor)}>
              {v === 'month' ? 'Month' : v === 'week' ? 'Week' : 'List'}
            </button>
          ))}
        </div>
      </div>

      <div className={s.filters}>
        {depts.length > 0 && (
          <select aria-label="Department" value={dept} onChange={(e) => { setDept(e.target.value); setPerson(''); }}>
            <option value="">All departments</option>
            {depts.map((d) => <option key={d.id} value={d.id}>{d.name}</option>)}
          </select>
        )}
        <select aria-label="Person" value={person} onChange={(e) => setPerson(e.target.value)}>
          <option value="">Everyone</option>
          {(data.employees || []).filter((e: any) => !dept || e.department_id === dept).map((e: any) => (
            <option key={e.id} value={e.id}>{e.is_me ? `${e.name} (me)` : e.name}</option>
          ))}
        </select>
        <fieldset className={s.toggles}>
          <legend className="sr-only">Show</legend>
          {SOURCES.map(([key, name]) => {
            const on = !off.includes(key);
            return (
              <label key={key} className={`${s.toggle} ${s[key] || ''} ${on ? '' : s.off}`}>
                <input type="checkbox" checked={on} onChange={() => setOff(on ? [...off, key] : off.filter((x) => x !== key))} />
                <span className={s.dot} aria-hidden="true" /> {name}
              </label>
            );
          })}
        </fieldset>
      </div>

      {view === 'month' && <Month range={range} anchor={anchor} today={data.today} items={items} restDays={restDays} covered={coveredDays} lead={lead} onDay={setDay} />}
      {view === 'week' && <Week range={range} today={data.today} items={items} restDays={restDays} covered={coveredDays} lead={lead} onItem={openItem} onDay={setDay} />}
      {view === 'list' && <List items={items} lead={lead} onItem={openItem} deptName={deptName} />}

      <p className="muted small">
        {hr ? 'You see leave types because you manage HR. Everyone else sees colleagues’ leave only as “Off”.' : 'Colleagues’ leave shows only as “Off”. Only HR and the person see the type.'}
        {' '}Birthdays show the day and month only. Set or hide yours in My details.
      </p>

      {day && (
        <DayDrawer day={day} items={items.filter((it) => covers(it, day))} lead={lead} hr={hr} deptName={deptName}
          coverage={coverage.filter((c) => c.date === day)} onClose={() => setDay(null)}
          onAdd={hr ? () => { setDay(null); setEditing(blankEvent(day)); } : undefined}
          onEdit={(it) => { setDay(null); setEditing(fromEvent(it)); }} />
      )}

      {editing && (
        <EventDrawer start={editing} depts={depts} busy={busy} onClose={() => setEditing(null)}
          onSave={async (form) => { if (await act(() => rpc('hr', 'calendar_event_save', { p_data: form }), form.id ? 'Event saved' : 'Event added')) setEditing(null); }}
          onDelete={editing.id ? async () => {
            if (!(await confirmDialog(`Delete “${editing.title}”? It disappears from everyone’s calendar. This cannot be undone.`))) return;
            if (await act(() => rpc('hr', 'calendar_event_delete', { p_id: editing.id }), 'Event deleted')) setEditing(null);
          } : undefined} />
      )}

      {panel === 'me' && (
        <MeDrawer profile={data.profile} busy={busy} onClose={() => setPanel('')}
          onSave={async (form) => { if (await act(() => rpc('hr', 'calendar_profile_save', { p_data: form }), 'Your calendar details are saved')) setPanel(''); }} />
      )}
      {panel === 'subscribe' && (
        <SubscribeDrawer profile={data.profile} busy={busy} items={items} range={range} onClose={() => setPanel('')}
          onNew={() => act(() => rpc('hr', 'calendar_feed_new'), 'New subscribe link made')}
          onStop={() => act(() => rpc('hr', 'calendar_feed_stop'), 'Subscribe link stopped')} />
      )}
      {panel === 'settings' && hr && (
        <SettingsDrawer pct={data.settings.coverage_pct} busy={busy} onClose={() => setPanel('')}
          onSave={async (pct) => { if (await act(() => rpc('hr', 'calendar_settings_save', { p_data: { coverage_pct: pct } }), 'Calendar settings saved')) setPanel(''); }} />
      )}
    </div>
  );
}

const plural = (n: number, word: string) => `${n} ${word}${n === 1 ? '' : 's'}`;

function Month({ range, anchor, today, items, restDays, covered, lead, onDay }: {
  range: { from: string; to: string }; anchor: string; today: string; items: Item[]; restDays: number[];
  covered: Set<string>; lead: boolean; onDay: (d: string) => void;
}) {
  const days = Array.from({ length: daysBetween(range.from, range.to) + 1 }, (_, i) => addDays(range.from, i));
  const month = anchor.slice(0, 7);
  return (
    <div className="card" style={{ padding: 0, overflow: 'hidden' }}>
      <div className={s.month} role="grid" aria-label="Month">
        {WEEKDAYS.map((w) => <div key={w} className={s.weekday} role="columnheader">{w}</div>)}
        {days.map((d) => {
          const here = items.filter((it) => covers(it, d));
          const cls = [s.cell, d.slice(0, 7) !== month ? s.outside : '', restDays.includes(isoDow(d)) ? s.rest : '',
            d === today ? s.today : '', covered.has(d) ? s.covered : ''].join(' ');
          return (
            <button key={d} type="button" role="gridcell" className={cls} onClick={() => onDay(d)}
              aria-label={`${shortDay(d)}, ${here.length ? plural(here.length, 'item') : 'nothing on'}${covered.has(d) ? ', coverage warning' : ''}`}>
              <span className={s.cellHead}>
                <span className={s.num}>{Number(d.slice(8))}</span>
                {covered.has(d) && <Icon name="warn" size={13} />}
              </span>
              {here.slice(0, 3).map((it) => (
                <span key={`${it.source}-${it.id}`} className={`${s.chip} ${toneOf(it)} ${it.draft ? s.draft : ''}`} title={label(it, lead)}>
                  {timeText(it) && <b>{it.start === d ? it.start_time : ''} </b>}{label(it, lead)}
                </span>
              ))}
              {here.length > 3 && <span className={s.more}>{here.length - 3} more</span>}
              {here.length > 0 && <span className={s.count} aria-hidden="true">{here.slice(0, 6).map((it) => <span key={`${it.source}-${it.id}`} className={`${s.dot} ${toneOf(it)}`} />)}</span>}
            </button>
          );
        })}
      </div>
    </div>
  );
}

function Week({ range, today, items, restDays, covered, lead, onItem, onDay }: {
  range: { from: string; to: string }; today: string; items: Item[]; restDays: number[]; covered: Set<string>;
  lead: boolean; onItem: (it: Item) => void; onDay: (d: string) => void;
}) {
  const days = Array.from({ length: 7 }, (_, i) => addDays(range.from, i));
  return (
    <div className={s.week}>
      {days.map((d) => {
        const here = items.filter((it) => covers(it, d)).sort((a, b) => Number(!a.all_day) - Number(!b.all_day) || String(a.start_time || '').localeCompare(String(b.start_time || '')));
        return (
          <section key={d} className={`${s.day} ${d === today ? s.today : ''} ${restDays.includes(isoDow(d)) ? s.rest : ''}`} aria-label={shortDay(d)}>
            <h3>
              <button type="button" className="ghost small" style={{ padding: 0, minHeight: 0 }} onClick={() => onDay(d)}>{shortDay(d)}</button>
              {covered.has(d) && <span className="badge overdue">Low cover</span>}
            </h3>
            {here.length === 0 && <span className="muted small">Nothing on</span>}
            {here.map((it) => (
              <button key={`${it.source}-${it.id}`} type="button" className={`${s.item} ${toneOf(it)} ${it.draft ? s.draft : ''}`} onClick={() => onItem(it)}>
                <strong>{label(it, lead)}</strong>
                <span className={s.meta}>{[timeText(it), it.location, it.draft ? 'Not published' : ''].filter(Boolean).join(', ') || (it.start !== it.end ? dateRange(it) : '')}</span>
              </button>
            ))}
          </section>
        );
      })}
    </div>
  );
}

function List({ items, lead, onItem, deptName }: { items: Item[]; lead: boolean; onItem: (it: Item) => void; deptName: (id: string) => string }) {
  const groups = useMemo(() => {
    const map = new Map<string, Item[]>();
    items.forEach((it) => { map.set(it.start, [...(map.get(it.start) || []), it]); });
    return Array.from(map.entries()).sort((a, b) => a[0].localeCompare(b[0]));
  }, [items]);
  if (groups.length === 0) return <div className="card"><EmptyState compact icon="leave" title="Nothing this month" line="Approved leave, holidays, birthdays and events show up here." /></div>;
  return (
    <div className={`card ${s.list}`}>
      {groups.map(([d, rows]) => (
        <section key={d}>
          <h3>{shortDay(d)}</h3>
          <ul>{rows.map((it) => <li key={`${it.source}-${it.id}`}><ItemRow it={it} lead={lead} deptName={deptName} onClick={() => onItem(it)} /></li>)}</ul>
        </section>
      ))}
    </div>
  );
}

function ItemRow({ it, lead, deptName, onClick }: { it: Item; lead: boolean; deptName: (id: string) => string; onClick?: () => void }) {
  const sourceName = SOURCES.find(([k]) => k === it.source)?.[1] || it.source;
  const meta = [
    it.source === 'event' ? CATEGORY[it.category] : sourceName.replace(/s$/, ''),
    it.start !== it.end ? dateRange(it) : '', timeText(it), it.location,
    it.source === 'event' && it.audience === 'department' ? `For ${it.department || deptName(it.department_id)}` : '',
    it.draft ? 'Not published' : '', it.overdue ? 'Overdue' : '',
  ].filter(Boolean).join(', ');
  const body = (<><strong>{label(it, lead)}</strong><span className={s.meta}>{meta}</span>{it.source === 'event' && it.detail && <span className={s.meta}>{it.detail}</span>}</>);
  return onClick
    ? <button type="button" className={`${s.item} ${toneOf(it)}`} onClick={onClick}>{body}</button>
    : <div className={`${s.item} ${toneOf(it)}`}>{body}</div>;
}

function DayDrawer({ day, items, lead, hr, deptName, coverage, onClose, onAdd, onEdit }: {
  day: string; items: Item[]; lead: boolean; hr: boolean; deptName: (id: string) => string; coverage: any[];
  onClose: () => void; onAdd?: () => void; onEdit: (it: Item) => void;
}) {
  return (
    <Drawer open title={toDate(day).toLocaleDateString(undefined, { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric', timeZone: 'UTC' })}
      subtitle={items.length ? plural(items.length, 'item') : 'Nothing on'} onClose={onClose}
      footer={<><button type="button" onClick={onClose}>Close</button>{onAdd && <button type="button" className="primary" onClick={onAdd}><Icon name="plus" size={15} /> Add event</button>}</>}>
      {coverage.map((c) => (
        <p key={c.department_id} className="small" style={{ color: 'var(--warn)', marginTop: 0 }}>
          <Icon name="warn" size={14} /> {c.department}: {c.off} of {c.headcount} off ({c.pct}%). {c.people?.join(', ')}
        </p>
      ))}
      {items.length === 0 ? <EmptyState compact icon="leave" title="Nothing on this day" /> : (
        <ul className={s.dayList}>
          {items.map((it) => <li key={`${it.source}-${it.id}`}><ItemRow it={it} lead={lead} deptName={deptName} onClick={hr && it.source === 'event' ? () => onEdit(it) : undefined} /></li>)}
        </ul>
      )}
    </Drawer>
  );
}

const blankEvent = (date: string) => ({
  title: '', category: 'event', starts_on: date, ends_on: date, all_day: true, start_time: '09:00', end_time: '10:00',
  location: '', audience: 'everyone', department_id: '', details: '',
});
const fromEvent = (it: Item) => ({
  id: it.id, title: it.title, category: it.category, starts_on: it.start, ends_on: it.end, all_day: !!it.all_day,
  start_time: it.start_time || '09:00', end_time: it.end_time || '10:00', location: it.location || '', audience: it.audience,
  department_id: it.department_id || '', details: it.detail || '',
});

function EventDrawer({ start, depts, busy, onClose, onSave, onDelete }: {
  start: any; depts: any[]; busy: boolean; onClose: () => void; onSave: (form: any) => void; onDelete?: () => void;
}) {
  const [form, setForm] = useState<any>(start);
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const sameDay = form.starts_on === form.ends_on;
  const badTimes = !form.all_day && sameDay && form.start_time && form.end_time && form.end_time <= form.start_time;
  const submit = (e: FormEvent) => {
    e.preventDefault();
    onSave({ ...form, ends_on: form.ends_on || form.starts_on, department_id: form.audience === 'department' ? form.department_id : null,
      start_time: form.all_day ? null : form.start_time, end_time: form.all_day ? null : form.end_time });
  };
  return (
    <Drawer open title={start.id ? 'Edit company event' : 'Add a company event'} subtitle="Shows on the team calendar for the people it is for" onClose={onClose}
      footer={<>
        {onDelete && <button type="button" className="ghost" disabled={busy} onClick={onDelete} style={{ marginRight: 'auto' }}>Delete</button>}
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" form="cal-event" disabled={busy || !!badTimes}>{start.id ? 'Save' : 'Add event'}</button>
      </>}>
      <form id="cal-event" className="form-grid" onSubmit={submit}>
        <label style={{ gridColumn: '1 / -1' }}>Title
          <input required maxLength={200} value={form.title} placeholder="Quarterly all hands, Office closed, Year-end deadline" onChange={(e) => set({ title: e.target.value })} />
        </label>
        <label>Category
          <select value={form.category} onChange={(e) => set({ category: e.target.value })}>
            {Object.entries(CATEGORY).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        <label>For
          <select value={form.audience} onChange={(e) => set({ audience: e.target.value })}>
            <option value="everyone">Everyone</option>
            <option value="department" disabled={depts.length === 0}>One department</option>
          </select>
        </label>
        {form.audience === 'department' && (
          <label style={{ gridColumn: '1 / -1' }}>Department
            <select required value={form.department_id} onChange={(e) => set({ department_id: e.target.value })}>
              <option value="">Choose a department</option>
              {depts.map((d) => <option key={d.id} value={d.id}>{d.name}</option>)}
            </select>
            <span className="muted small">Only that department and HR see it.</span>
          </label>
        )}
        <label>Starts<input type="date" required value={form.starts_on} onChange={(e) => set({ starts_on: e.target.value, ends_on: !form.ends_on || form.ends_on < e.target.value ? e.target.value : form.ends_on })} /></label>
        <label>Ends<input type="date" required min={form.starts_on} value={form.ends_on} onChange={(e) => set({ ends_on: e.target.value })} /></label>
        <label style={{ gridColumn: '1 / -1', flexDirection: 'row', alignItems: 'center', gap: 8 }}>
          <input type="checkbox" checked={form.all_day} onChange={(e) => set({ all_day: e.target.checked })} /> All day
        </label>
        {!form.all_day && (
          <>
            <label>Start time<input type="time" required value={form.start_time} onChange={(e) => set({ start_time: e.target.value })} /></label>
            <label>End time<input type="time" required value={form.end_time} onChange={(e) => set({ end_time: e.target.value })} />
              {badTimes && <span className="small" style={{ color: 'var(--danger)' }}>End after the start time</span>}
            </label>
          </>
        )}
        <label style={{ gridColumn: '1 / -1' }}>Location<input maxLength={200} value={form.location} placeholder="Main office, 2nd floor, or a video link" onChange={(e) => set({ location: e.target.value })} /></label>
        <label style={{ gridColumn: '1 / -1' }}>Details<textarea rows={3} maxLength={2000} value={form.details} placeholder="What to bring, who to ask" onChange={(e) => set({ details: e.target.value })} /></label>
      </form>
    </Drawer>
  );
}

function MeDrawer({ profile, busy, onClose, onSave }: { profile: any; busy: boolean; onClose: () => void; onSave: (form: any) => void }) {
  const [form, setForm] = useState<any>({
    birth_day: profile?.birth_day ? String(profile.birth_day) : '', birth_month: profile?.birth_month ? String(profile.birth_month) : '',
    hide_birthday: !!profile?.hide_birthday, hide_anniversary: !!profile?.hide_anniversary,
  });
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const maxDay = form.birth_month === '2' ? 29 : ['4', '6', '9', '11'].includes(form.birth_month) ? 30 : 31;
  const half = (form.birth_day === '') !== (form.birth_month === '');
  const submit = (e: FormEvent) => {
    e.preventDefault();
    onSave({ birth_day: form.birth_day || null, birth_month: form.birth_month || null, hide_birthday: form.hide_birthday, hide_anniversary: form.hide_anniversary });
  };
  return (
    <Drawer open title="My calendar details" subtitle="Your birthday and work anniversary on the team calendar" onClose={onClose}
      footer={profile ? <><button type="button" onClick={onClose}>Cancel</button><button className="primary" form="cal-me" disabled={busy || half}>Save</button></> : <button type="button" onClick={onClose}>Close</button>}>
      {!profile ? (
        <p className="muted">You do not have an employee record in this company, so there is nothing to show for you. Ask HR to add you.</p>
      ) : (
        <form id="cal-me" className="form-grid" onSubmit={submit}>
          <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>Only the day and month are kept, never the year, so nobody can work out your age.</p>
          <label>Birthday month
            <select value={form.birth_month} onChange={(e) => set({ birth_month: e.target.value, birth_day: form.birth_day && Number(form.birth_day) > (e.target.value === '2' ? 29 : ['4', '6', '9', '11'].includes(e.target.value) ? 30 : 31) ? '' : form.birth_day })}>
              <option value="">Not set</option>
              {MONTHS.map((m, i) => <option key={m} value={String(i + 1)}>{m}</option>)}
            </select>
          </label>
          <label>Day
            <select value={form.birth_day} onChange={(e) => set({ birth_day: e.target.value })}>
              <option value="">Not set</option>
              {Array.from({ length: maxDay }, (_, i) => <option key={i} value={String(i + 1)}>{i + 1}</option>)}
            </select>
          </label>
          {half && <p className="small" style={{ gridColumn: '1 / -1', color: 'var(--danger)', margin: 0 }}>Choose both the day and the month, or neither.</p>}
          <label style={{ gridColumn: '1 / -1', flexDirection: 'row', alignItems: 'center', gap: 8 }}>
            <input type="checkbox" checked={form.hide_birthday} onChange={(e) => set({ hide_birthday: e.target.checked })} /> Hide my birthday from the calendar
          </label>
          <label style={{ gridColumn: '1 / -1', flexDirection: 'row', alignItems: 'center', gap: 8 }}>
            <input type="checkbox" checked={form.hide_anniversary} onChange={(e) => set({ hide_anniversary: e.target.checked })} /> Hide my work anniversary
          </label>
          {form.birth_month && form.birth_day && !form.hide_birthday && (
            <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>Colleagues will see your birthday on {dayMonth(`2024-${form.birth_month.padStart(2, '0')}-${form.birth_day.padStart(2, '0')}`)}.</p>
          )}
          {profile.start_date && !form.hide_anniversary && <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>Your work anniversary is {dayMonth(profile.start_date)}, from your start date.</p>}
        </form>
      )}
    </Drawer>
  );
}

// Client-side .ics of what is on screen now, with the same labels (so the same privacy) as the page
function icsFor(items: Item[]) {
  const esc = (v: string) => String(v || '').replace(/\\/g, '\\\\').replace(/;/g, '\\;').replace(/,/g, '\\,').replace(/\r?\n/g, '\\n');
  const fold = (line: string) => (line.length <= 70 ? line : line.match(/.{1,70}/g)!.join('\r\n '));
  const compact = (d: string) => d.replace(/-/g, '');
  const stamp = new Date().toISOString().replace(/[-:]/g, '').replace(/\.\d+/, '');
  const plusHour = (t: string) => { const [h, m] = t.split(':').map(Number); return `${String(Math.min(23, h + 1)).padStart(2, '0')}${String(m).padStart(2, '0')}00`; };
  const events = items.map((it) => {
    const timed = !it.all_day && it.start_time;
    const lines = ['BEGIN:VEVENT', fold(`UID:${it.source}-${it.id}@team-calendar`), `DTSTAMP:${stamp}`,
      timed ? `DTSTART:${compact(it.start)}T${it.start_time.replace(':', '')}00` : `DTSTART;VALUE=DATE:${compact(it.start)}`,
      timed ? `DTEND:${compact(it.end_time ? it.end : it.start)}T${it.end_time ? `${it.end_time.replace(':', '')}00` : plusHour(it.start_time)}` : `DTEND;VALUE=DATE:${compact(addDays(it.end, 1))}`,
      fold(`SUMMARY:${esc(label(it, true))}`)];
    if (it.location) lines.push(fold(`LOCATION:${esc(it.location)}`));
    if (it.source === 'event' && it.detail) lines.push(fold(`DESCRIPTION:${esc(it.detail)}`));
    lines.push('TRANSP:TRANSPARENT', 'END:VEVENT');
    return lines.join('\r\n');
  });
  return ['BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//Team calendar//EN', 'CALSCALE:GREGORIAN', 'METHOD:PUBLISH', ...events, 'END:VCALENDAR', ''].join('\r\n');
}

function SubscribeDrawer({ profile, busy, items, range, onClose, onNew, onStop }: {
  profile: any; busy: boolean; items: Item[]; range: { from: string; to: string }; onClose: () => void;
  onNew: () => Promise<any>; onStop: () => Promise<any>;
}) {
  const [token, setToken] = useState('');
  const origin = typeof window !== 'undefined' ? window.location.origin : '';
  const link = token ? `${origin}/api/hr/calendar/${token}.ics` : '';
  const download = () => {
    const blob = new Blob([icsFor(items)], { type: 'text/calendar;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url; a.download = `team-calendar-${range.from}-to-${range.to}.ics`; a.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  };
  const make = async () => {
    if (profile?.has_feed && !(await confirmDialog('Make a new link? Your old link stops working, so calendars using it stop updating.'))) return;
    const result = await onNew();
    if (result && result.token) setToken(result.token);
  };
  const stop = async () => {
    if (!(await confirmDialog('Stop your subscribe link? Calendars using it stop updating.'))) return;
    if (await onStop()) setToken('');
  };
  const copy = async () => {
    try { await navigator.clipboard.writeText(link); toast.success('Link copied'); } catch { toast.error('Could not copy. Select the link and copy it.'); }
  };
  return (
    <Drawer open title="Subscribe or export" subtitle="Add the team calendar to Google, Outlook or Apple Calendar" onClose={onClose}
      footer={<button type="button" onClick={onClose}>Close</button>}>
      <div className="stack">
        <section>
          <h3 style={{ marginTop: 0 }}>Download what you see</h3>
          <p className="muted small">A one-off .ics file of the {items.length} {items.length === 1 ? 'item' : 'items'} in this view, with your filters. It does not update.</p>
          <button type="button" onClick={download} disabled={items.length === 0}>Download .ics</button>
        </section>
        <section>
          <h3>Private subscribe link</h3>
          {!profile ? (
            <p className="muted small">You need an employee record in this company to subscribe. Ask HR to add you.</p>
          ) : (
            <>
              <p className="muted small">Your calendar app checks this link every hour or so. It shows the last 60 days and the year ahead, with the same privacy as this page. Anyone with the link can read it, so keep it to yourself. It stops working if you make a new one, stop it, or leave the company.</p>
              {link ? (
                <>
                  <input readOnly value={link} aria-label="Subscribe link" onFocus={(e) => e.target.select()} />
                  <p className="muted small">Copy it now. For safety it is shown only once; make a new link if you lose it.</p>
                  <div className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'wrap' }}>
                    <button type="button" className="primary" onClick={copy}><Icon name="copy" size={15} /> Copy link</button>
                    <a className="button" href={link.replace(/^https?:/, 'webcal:')}>Open in Apple Calendar</a>
                  </div>
                </>
              ) : (
                <p className="small">{profile.has_feed ? `You have a link, made ${formatDate(profile.feed_created_at)}.` : 'You have no link yet.'}</p>
              )}
              <div className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'wrap', marginTop: 8 }}>
                <button type="button" disabled={busy} onClick={make}>{profile.has_feed || link ? 'Make a new link' : 'Make my link'}</button>
                {(profile.has_feed || link) && <button type="button" className="ghost" disabled={busy} onClick={stop}>Stop the link</button>}
              </div>
            </>
          )}
        </section>
      </div>
    </Drawer>
  );
}

function SettingsDrawer({ pct, busy, onClose, onSave }: { pct: number; busy: boolean; onClose: () => void; onSave: (pct: number) => void }) {
  const [value, setValue] = useState(String(pct));
  return (
    <Drawer open title="Calendar settings" onClose={onClose}
      footer={<><button type="button" onClick={onClose}>Cancel</button><button className="primary" form="cal-settings" disabled={busy}>Save</button></>}>
      <form id="cal-settings" className="form-grid" onSubmit={(e) => { e.preventDefault(); onSave(Number(value)); }}>
        <label style={{ gridColumn: '1 / -1' }}>Coverage warning (percent of a department off)
          <input type="number" required min={1} max={100} step={1} inputMode="numeric" value={value} onChange={(e) => setValue(e.target.value)} />
          <span className="muted small">Warn when more than this share of a department is on approved leave on a working day. Rest days come from the overtime settings, and public holidays are skipped. 30% by default.</span>
        </label>
      </form>
    </Drawer>
  );
}
