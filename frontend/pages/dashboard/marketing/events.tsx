import { useRouter } from 'next/router';
import { FormEvent, KeyboardEvent, useCallback, useEffect, useMemo, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import MarketingNav from '@/components/MarketingNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import { pctText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Events and webinars: in person, online or hybrid. A public page at /event/<key> takes registrations
// (free or pay-later tickets, custom questions, a waitlist when full). People get a confirmation email
// and reminders a day and an hour before. On the day, staff check people in from the list or by the
// ticket code. Afterwards, attendees or no-shows go to a marketing list or become CRM leads.
// All reads and writes go through marketing.event_* (migration 851).

export default function EventsPage() {
  return <AppShell><EventsApp /></AppShell>;
}

type Format = 'in_person' | 'online' | 'hybrid';
type EventRow = {
  id: string; key: string; title: string; summary: string | null; status: string; format: Format; when: string; where: string;
  starts_at: string; ends_at: string; timezone: string; capacity: number | null; waitlist: boolean;
  registered: number; waitlisted: number; cancelled: number; checked_in: number; revenue: number; due: number; currency: string | null;
  ended: boolean; followup_sent_at: string | null;
};
type Overview = {
  events: EventRow[];
  stats: { upcoming: number; registered_upcoming: number; past_registered: number; past_checked_in: number; revenue: number; due: number };
  lists: { id: string; name: string; members: number }[];
  can_edit: boolean; can_manage: boolean; url: string;
};
type Question = { id: string; label: string; type: 'text' | 'long_text' | 'choice' | 'yes_no'; required?: boolean; options?: string[] };
type TicketType = { id?: string; name: string; price: number | string; currency: string; capacity: number | string | null; is_active?: boolean; taken?: number };
type Reg = {
  id: string; name: string; email: string; phone: string | null; status: 'registered' | 'waitlisted' | 'cancelled'; payment: string;
  amount: number; currency: string | null; code: string; answers: Record<string, string>; ticket: string | null;
  checked_in_at: string | null; checked_in_by: string | null; source: string; created_at: string; lead_id: string | null; contact_id: string | null;
};
type Detail = {
  event: EventRow & { description: string | null; online_url: string | null; venue: string | null; questions: Question[]; reminders: boolean;
    starts_local: string; ends_local: string; followup_list_id: string | null; created_by_name: string | null };
  tickets: TicketType[]; registrations: Reg[];
  emails: { sent: number; waiting: number; not_sent: number };
  link: string; can_edit: boolean; can_manage: boolean;
};

const FORMATS: { value: Format; label: string }[] = [
  { value: 'in_person', label: 'In person' }, { value: 'online', label: 'Online' }, { value: 'hybrid', label: 'Hybrid' }
];
const FORMAT_NAME: Record<Format, string> = { in_person: 'In person', online: 'Online', hybrid: 'Hybrid' };
const STATUS: Record<string, { label: string; badge: string }> = {
  draft: { label: 'Draft', badge: 'draft' },
  published: { label: 'Taking registrations', badge: 'active' },
  closed: { label: 'Registration closed', badge: 'pending' },
  cancelled: { label: 'Cancelled', badge: 'cancelled' }
};
const REG_STATUS: Record<string, { label: string; badge: string }> = {
  registered: { label: 'Registered', badge: 'active' },
  waitlisted: { label: 'Waitlist', badge: 'pending' },
  cancelled: { label: 'Cancelled', badge: 'cancelled' }
};
const money = (v: number, currency?: string | null) => `${currency || ''} ${Number(v || 0).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`.trim();
const time = (v?: string | null) => (v ? new Date(v).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit' }) : '-');

const zones = (): string[] => {
  try { return (Intl as any).supportedValuesOf('timeZone') as string[]; } catch { return ['UTC']; }
};
const myZone = () => { try { return Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC'; } catch { return 'UTC'; } };
const localIn = (days: number, hour: number) => {
  const d = new Date(); d.setDate(d.getDate() + days); d.setHours(hour, 0, 0, 0);
  const pad = (n: number) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:00`;
};

type View = 'upcoming' | 'past' | 'all';
const VIEWS: View[] = ['upcoming', 'past', 'all'];
const VIEW_NAMES: Record<View, string> = { upcoming: 'Upcoming', past: 'Past', all: 'All' };

function EventsApp() {
  const router = useRouter();
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('upcoming');
  const [editing, setEditing] = useState<Detail['event'] | 'new' | null>(null);
  const [editTickets, setEditTickets] = useState<TicketType[]>([]);
  const openId = typeof router.query.id === 'string' ? router.query.id : '';

  const load = useCallback(async () => {
    try { setData(await rpc<Overview>('marketing', 'event_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const open = (id: string | null) => router.replace({ pathname: router.pathname, query: id ? { id } : {} }, undefined, { shallow: true, scroll: false });

  const head = (
    <PageHead title="Events and webinars" line="Run in-person, online or hybrid events with a public sign-up page, tickets, reminders, a waitlist and check-in.">
      {data?.can_edit && <button className="primary" onClick={() => { setEditTickets([{ name: 'General admission', price: 0, currency: 'USD', capacity: '' }]); setEditing('new'); }}>New event</button>}
    </PageHead>
  );

  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="Events didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" aria-busy="true"><MarketingNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={4} columns={5} /></div>;

  const term = q.trim().toLowerCase();
  const matches = data.events.filter((e) => !term || `${e.title} ${e.where} ${e.summary || ''}`.toLowerCase().includes(term));
  const inView = (e: EventRow, v: View) => v === 'all' || (v === 'past' ? e.ended : !e.ended);
  const shown = matches.filter((e) => inView(e, view));
  const s = data.stats;
  const currency = data.events.find((e) => e.currency)?.currency || '';

  return (
    <div className="stack">
      <MarketingNav />
      {head}
      {data.events.length === 0 ? (
        <div className="card"><EmptyState icon="party" title="No events yet" line="Set up a launch evening, a webinar or an open day. Share the link and people register themselves."
          action={data.can_edit ? { label: 'New event', onClick: () => { setEditTickets([{ name: 'General admission', price: 0, currency: 'USD', capacity: '' }]); setEditing('new'); } } : undefined} /></div>
      ) : (
        <>
          <div className="stats">
            <Stat label="Upcoming events" value={s.upcoming.toLocaleString()} note={`${s.registered_upcoming.toLocaleString()} people registered`} />
            <Stat label="Attendance, past events" value={pctText(s.past_checked_in, s.past_registered)} note={`${s.past_checked_in.toLocaleString()} of ${s.past_registered.toLocaleString()} came`} />
            <Stat label="Ticket revenue paid" value={money(s.revenue, currency)} note={Number(s.due) > 0 ? `${money(s.due, currency)} still to pay` : 'Nothing waiting to be paid'} tone={Number(s.due) > 0 ? 'warn' : undefined} />
          </div>
          <div className={m.toolbar}>
            <input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Search by title or place" aria-label="Search events" />
            <Segmented label="Filter events" value={view} onChange={setView}
              options={VIEWS.map((v) => ({ value: v, label: `${VIEW_NAMES[v]} ${matches.filter((e) => inView(e, v)).length}` }))} />
          </div>
          <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'event' : 'events'} shown</p>
          {shown.length === 0 ? (
            <div className="card"><EmptyState compact icon="party" title="No events match" line="Nothing fits this search and filter." action={{ label: 'Clear filters', onClick: () => { setQ(''); setView('all'); } }} /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <caption className="sr-only">Events</caption>
                <thead><tr><th scope="col">Event</th><th scope="col">Status</th><th scope="col" className="num">Registered</th><th scope="col" className={`num ${m.hideSm}`}>{view === 'upcoming' ? 'Waitlist' : 'Attended'}</th><th scope="col" className={`num ${m.hideSm}`}>Revenue</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {shown.map((e) => (
                    <tr key={e.id}>
                      <td className="wrap"><button type="button" className="link" onClick={() => open(e.id)}><strong>{e.title}</strong></button>
                        <div className="muted small">{e.when} · {FORMAT_NAME[e.format]}{e.format !== 'online' ? `, ${e.where}` : ''}</div></td>
                      <td><span className={`badge ${e.ended && e.status !== 'cancelled' ? 'paid' : STATUS[e.status]?.badge}`}>{e.ended && e.status !== 'cancelled' ? 'Finished' : STATUS[e.status]?.label}</span></td>
                      <td className="num">{e.registered.toLocaleString()}{e.capacity ? <span className="muted small"> / {e.capacity}</span> : null}</td>
                      <td className={`num ${m.hideSm}`}>{view === 'upcoming' ? e.waitlisted.toLocaleString() : `${e.checked_in} (${pctText(e.checked_in, e.registered)})`}</td>
                      <td className={`num ${m.hideSm}`}>{Number(e.revenue) > 0 || Number(e.due) > 0 ? money(e.revenue, e.currency) : '-'}</td>
                      <td className="row-actions"><button className="small" onClick={() => open(e.id)} aria-label={`Open ${e.title}`}>Open</button></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}
      <p className={m.hint}>Paid tickets are pay later: people see the price when they register, and you mark them paid here. Online links only go to registered people, in their email and on their ticket.</p>

      {openId && <EventDrawer id={openId} lists={data.lists} onClose={() => open(null)} onChanged={load}
        onEdit={(ev, tickets) => { setEditTickets(tickets); setEditing(ev); }} />}
      {editing && <EventForm initial={editing === 'new' ? null : editing} tickets={editTickets} onClose={() => setEditing(null)}
        onSaved={(id) => { setEditing(null); load(); open(id); }} />}
    </div>
  );
}

// ------------------------------------------------------------------ create and edit
function EventForm({ initial, tickets: startTickets, onClose, onSaved }: {
  initial: Detail['event'] | null; tickets: TicketType[]; onClose: () => void; onSaved: (id: string) => void;
}) {
  const tzList = useMemo(zones, []);
  const [f, setF] = useState(() => ({
    title: initial?.title || '', summary: initial?.summary || '', description: initial?.description || '',
    format: (initial?.format || 'in_person') as Format, venue: initial?.venue || '', online_url: initial?.online_url || '',
    timezone: initial?.timezone || myZone(), starts_local: initial?.starts_local || localIn(14, 18), ends_local: initial?.ends_local || localIn(14, 20),
    capacity: initial?.capacity ? String(initial.capacity) : '', waitlist: initial ? initial.waitlist : true, reminders: initial ? initial.reminders : true
  }));
  const [tickets, setTickets] = useState<TicketType[]>(startTickets.filter((t) => t.is_active !== false));
  const [questions, setQuestions] = useState<Question[]>(initial?.questions || []);
  const [err, setErr] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof f, v: any) => setF({ ...f, [k]: v });
  const setTicket = (i: number, patch: Partial<TicketType>) => setTickets(tickets.map((t, n) => (n === i ? { ...t, ...patch } : t)));
  const setQuestion = (i: number, patch: Partial<Question>) => setQuestions(questions.map((x, n) => (n === i ? { ...x, ...patch } : x)));

  const save = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setErr('');
      try {
        const id = await rpc<string>('marketing', 'event_save', {
          p_id: initial?.id || null,
          p_data: { ...f, capacity: f.capacity || null,
            tickets: tickets.map((t) => ({ id: t.id, name: t.name, price: t.price === '' ? 0 : t.price, currency: (t.currency || '').toUpperCase(), capacity: t.capacity || null })),
            questions: questions.map((x) => ({ ...x, options: x.type === 'choice' ? (x.options || []).map((o) => o.trim()).filter(Boolean) : undefined })) }
        });
        toast.success(initial ? 'Event saved' : 'Event created as a draft');
        onSaved(id);
      } catch (ex: any) { setErr(ex.message); }
    });
  };

  return (
    <Drawer open title={initial ? 'Edit event' : 'New event'} subtitle={initial ? initial.title : 'Starts as a draft. Publish it to open registration.'} onClose={onClose} width={620}
      footer={<><button type="button" className="ghost" onClick={onClose}>Cancel</button><button className="primary" form="event-form" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button></>}>
      <form id="event-form" onSubmit={save} className="stack">
        <label>Title<input required maxLength={150} value={f.title} onChange={(e) => set('title', e.target.value)} placeholder="For example, Spring product launch" /></label>
        <label>Summary<input maxLength={300} value={f.summary} onChange={(e) => set('summary', e.target.value)} placeholder="One line people see first" /></label>
        <label>Description<textarea rows={4} maxLength={5000} value={f.description} onChange={(e) => set('description', e.target.value)} /></label>
        <div>
          <span className="small">Where it happens</span>
          <Segmented label="Event format" value={f.format} onChange={(v) => set('format', v)} options={FORMATS} />
        </div>
        {f.format !== 'online' && <label>Venue<input required maxLength={300} value={f.venue} onChange={(e) => set('venue', e.target.value)} placeholder="Name and address" /></label>}
        {f.format !== 'in_person' && <label>Online link<input required type="url" value={f.online_url} onChange={(e) => set('online_url', e.target.value)} placeholder="https://" />
          <span className="muted small">Only registered people get this link.</span></label>}
        <div className="form-grid">
          <label>Starts<input required type="datetime-local" value={f.starts_local} onChange={(e) => set('starts_local', e.target.value)} /></label>
          <label>Ends<input required type="datetime-local" value={f.ends_local} onChange={(e) => set('ends_local', e.target.value)} /></label>
        </div>
        <label>Time zone<select value={f.timezone} onChange={(e) => set('timezone', e.target.value)}>
          {!tzList.includes(f.timezone) && <option value={f.timezone}>{f.timezone}</option>}
          {tzList.map((z) => <option key={z} value={z}>{z.replace(/_/g, ' ')}</option>)}
        </select></label>
        <div className="form-grid">
          <label>Capacity<input type="number" min={1} max={100000} inputMode="numeric" value={f.capacity} onChange={(e) => set('capacity', e.target.value)} placeholder="No limit" /></label>
          <div className="stack" style={{ gap: 6, alignSelf: 'end' }}>
            <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}><input type="checkbox" style={{ width: 'auto' }} checked={f.waitlist} onChange={(e) => set('waitlist', e.target.checked)} /> Waitlist when full</label>
            <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}><input type="checkbox" style={{ width: 'auto' }} checked={f.reminders} onChange={(e) => set('reminders', e.target.checked)} /> Email reminders a day and an hour before</label>
          </div>
        </div>

        <fieldset className="stack" style={{ border: '1px solid var(--border)', borderRadius: 12, padding: 12, gap: 10 }}>
          <legend className="small">Tickets</legend>
          {tickets.length === 0 && <p className="muted small" style={{ margin: 0 }}>No tickets: registration is free.</p>}
          {tickets.map((t, i) => (
            <div key={t.id || `new-${i}`} className="form-grid" style={{ alignItems: 'end' }}>
              <label>Name<input required maxLength={100} value={t.name} onChange={(e) => setTicket(i, { name: e.target.value })} /></label>
              <label>Price<input type="number" min={0} step="0.01" inputMode="decimal" value={t.price} onChange={(e) => setTicket(i, { price: e.target.value })} /></label>
              <label>Currency<input maxLength={3} value={t.currency} onChange={(e) => setTicket(i, { currency: e.target.value.toUpperCase() })} /></label>
              <label>Places<input type="number" min={1} inputMode="numeric" value={t.capacity ?? ''} onChange={(e) => setTicket(i, { capacity: e.target.value })} placeholder="Any" /></label>
              <button type="button" className="ghost small" onClick={() => setTickets(tickets.filter((_, n) => n !== i))} aria-label={`Remove ticket ${t.name}`}>Remove</button>
            </div>
          ))}
          {tickets.length < 10 && <button type="button" className="small" style={{ justifySelf: 'start' }} onClick={() => setTickets([...tickets, { name: '', price: 0, currency: tickets[0]?.currency || 'USD', capacity: '' }])}><Icon name="plus" size={14} /> Add a ticket</button>}
          <p className="muted small" style={{ margin: 0 }}>A price above 0 is pay later: you mark each person paid on the event.</p>
        </fieldset>

        <fieldset className="stack" style={{ border: '1px solid var(--border)', borderRadius: 12, padding: 12, gap: 10 }}>
          <legend className="small">Questions on the sign-up form</legend>
          <p className="muted small" style={{ margin: 0 }}>Name and email are always asked. Add up to 10 more.</p>
          {questions.map((x, i) => (
            <div key={x.id} className="stack" style={{ gap: 6, borderTop: i ? '1px solid var(--border)' : 0, paddingTop: i ? 10 : 0 }}>
              <div className="form-grid" style={{ alignItems: 'end' }}>
                <label>Question<input required maxLength={200} value={x.label} onChange={(e) => setQuestion(i, { label: e.target.value })} /></label>
                <label>Answer type<select value={x.type} onChange={(e) => setQuestion(i, { type: e.target.value as Question['type'], options: e.target.value === 'choice' ? (x.options?.length ? x.options : ['', '']) : undefined })}>
                  <option value="text">Short answer</option><option value="long_text">Long answer</option><option value="choice">Pick one</option><option value="yes_no">Yes or no</option>
                </select></label>
              </div>
              {x.type === 'choice' && <label>Options, one per line<textarea rows={3} value={(x.options || []).join('\n')} onChange={(e) => setQuestion(i, { options: e.target.value.split('\n') })} /></label>}
              <div className={m.row} style={{ justifyContent: 'space-between' }}>
                <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}><input type="checkbox" style={{ width: 'auto' }} checked={!!x.required} onChange={(e) => setQuestion(i, { required: e.target.checked })} /> Required</label>
                <button type="button" className="ghost small" onClick={() => setQuestions(questions.filter((_, n) => n !== i))}>Remove question</button>
              </div>
            </div>
          ))}
          {questions.length < 10 && <button type="button" className="small" style={{ justifySelf: 'start' }}
            onClick={() => setQuestions([...questions, { id: `q${Date.now().toString(36)}`, label: '', type: 'text', required: false }])}><Icon name="plus" size={14} /> Add a question</button>}
        </fieldset>
        {err && <p className="error" role="alert">{err}</p>}
      </form>
    </Drawer>
  );
}

// ------------------------------------------------------------------ one event: people, check-in, follow-up
type Tab = 'people' | 'checkin' | 'after';

function EventDrawer({ id, lists, onClose, onChanged, onEdit }: {
  id: string; lists: Overview['lists']; onClose: () => void; onChanged: () => void; onEdit: (ev: Detail['event'], tickets: TicketType[]) => void;
}) {
  const [d, setD] = useState<Detail | null>(null);
  const [err, setErr] = useState('');
  const [tab, setTab] = useState<Tab>('people');
  const [q, setQ] = useState('');
  const [code, setCode] = useState('');
  const [adding, setAdding] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setD(await rpc<Detail>('marketing', 'event_detail', { p_id: id })); setErr(''); } catch (ex: any) { setErr(ex.message); }
  }, [id]);
  useEffect(() => { setD(null); load(); }, [load]);
  const refresh = async () => { await load(); onChanged(); };

  const act = (fn: () => Promise<unknown>, ok?: string) => run(async () => {
    try { await fn(); if (ok) toast.success(ok); await refresh(); } catch (ex: any) { toast.error('That didn’t work', { detail: ex.message }); }
  });

  const setStatus = async (status: string) => {
    if (status === 'cancelled' && !(await confirmDialog('Cancel this event? Everyone registered or waiting gets an email saying it is cancelled. This can’t be undone.'))) return;
    act(() => rpc('marketing', 'event_set_status', { p_id: id, p_status: status }),
      status === 'published' ? 'Registration is open' : status === 'closed' ? 'Registration closed' : status === 'cancelled' ? 'Event cancelled, people told' : 'Moved back to draft');
  };
  const remove = async () => {
    if (!d || !(await confirmDialog(`Delete ${d.event.title}? Its registrations go too. This can’t be undone.`))) return;
    run(async () => {
      try { await rpc('marketing', 'event_delete', { p_id: id }); toast.success('Event deleted'); onChanged(); onClose(); }
      catch (ex: any) { toast.error('Couldn’t delete', { detail: ex.message }); }
    });
  };
  const checkIn = (reg: Reg | null, undo = false) => run(async () => {
    try {
      const r = await rpc<{ name: string; already: boolean; payment: string; amount: number; currency: string }>('marketing', 'event_check_in',
        { p_event: id, p_id: reg?.id || null, p_code: reg ? null : code.trim(), p_undo: undo });
      if (undo) toast.success(`${r.name} is no longer checked in`);
      else if (r.already) toast.info(`${r.name} was already checked in`);
      else toast.success(`${r.name} checked in`, r.payment === 'at_door' && Number(r.amount) > 0 ? { detail: `Still to pay: ${money(r.amount, r.currency)}` } : undefined);
      setCode('');
      await refresh();
    } catch (ex: any) { toast.error('Not checked in', { detail: ex.message }); }
  });

  const copy = () => { if (d) navigator.clipboard?.writeText(d.link).then(() => toast.success('Link copied'), () => undefined); };

  if (err) return <Drawer open title="Event" onClose={onClose}><ErrorNotice title="This event didn’t load" message={err} onRetry={load} /></Drawer>;
  if (!d) return <Drawer open title="Event" onClose={onClose}><SkeletonTable rows={4} columns={3} /></Drawer>;

  const e = d.event;
  const term = q.trim().toLowerCase();
  const regs = d.registrations.filter((r) => !term || `${r.name} ${r.email} ${r.code} ${r.phone || ''}`.toLowerCase().includes(term));
  const live = d.registrations.filter((r) => r.status === 'registered');
  const noShows = e.ended ? live.filter((r) => !r.checked_in_at).length : 0;
  const canEdit = d.can_edit && e.status !== 'cancelled';
  const qLabel = (qid: string) => e.questions.find((x) => x.id === qid)?.label || qid;

  const footer = canEdit ? (
    <div className={m.row} style={{ flexWrap: 'wrap', gap: 8, width: '100%' }}>
      {e.status === 'draft' && !e.ended && <button className="primary" disabled={busy} onClick={() => setStatus('published')}>Publish and open registration</button>}
      {e.status === 'published' && <button disabled={busy} onClick={() => setStatus('closed')}>Close registration</button>}
      {e.status === 'closed' && !e.ended && <button disabled={busy} onClick={() => setStatus('published')}>Reopen registration</button>}
      <button className="ghost" disabled={busy} onClick={() => onEdit(e, d.tickets)}>Edit</button>
      {!e.ended && e.status !== 'draft' && <button className="ghost" disabled={busy} onClick={() => setStatus('cancelled')}>Cancel event</button>}
      {d.can_manage && <button className="ghost danger" disabled={busy} onClick={remove}>Delete</button>}
    </div>
  ) : d.can_manage ? <button className="ghost danger" disabled={busy} onClick={remove}>Delete</button> : undefined;

  return (
    <Drawer open title={e.title} subtitle={`${e.when} · ${FORMAT_NAME[e.format]}${e.format !== 'online' && e.venue ? `, ${e.venue}` : ''}`} onClose={onClose} width={720} footer={footer}>
      <div className="stack">
        <div className={m.row} style={{ flexWrap: 'wrap', gap: 8 }}>
          <span className={`badge ${STATUS[e.status]?.badge}`}>{e.ended && e.status !== 'cancelled' ? 'Finished' : STATUS[e.status]?.label}</span>
          {e.status !== 'draft' && (
            <span className={m.row} style={{ gap: 6, flexWrap: 'wrap' }}>
              <a className="button small ghost" href={d.link} target="_blank" rel="noreferrer"><Icon name="external" size={14} /> Event page</a>
              <button className="small ghost" onClick={copy}><Icon name="copy" size={14} /> Copy link</button>
            </span>
          )}
        </div>
        <div className="stats">
          <Stat label="Registered" value={`${live.length}${e.capacity ? ` / ${e.capacity}` : ''}`} note={`${e.waitlisted} on the waitlist, ${e.cancelled} cancelled`} />
          <Stat label={e.ended ? 'Attendance' : 'Checked in'} value={e.ended ? pctText(e.checked_in, e.registered) : String(e.checked_in)} note={e.ended ? `${e.checked_in} came, ${noShows} no-shows` : 'On the day'} />
          <Stat label="Revenue paid" value={money(e.revenue, e.currency)} note={Number(e.due) > 0 ? `${money(e.due, e.currency)} still to pay` : 'Pay later tickets'} />
        </div>
        <p className="muted small" style={{ margin: 0 }}>Emails: {d.emails.sent} sent, {d.emails.waiting} waiting{d.emails.not_sent ? `, ${d.emails.not_sent} not sent` : ''}.{e.reminders ? ' Reminders go a day and an hour before.' : ' Reminders are off.'}</p>

        <Segmented label="Event sections" value={tab} onChange={setTab}
          options={[{ value: 'people', label: `People ${d.registrations.length}` }, { value: 'checkin', label: 'Check-in' }, { value: 'after', label: 'After the event' }]} />

        {tab === 'people' && (
          <>
            <div className={m.toolbar}>
              <input type="search" value={q} onChange={(ev) => setQ(ev.target.value)} placeholder="Search name, email or code" aria-label="Search registrations" />
              {canEdit && !e.ended && <button className="small" onClick={() => setAdding(!adding)}>{adding ? 'Close' : 'Add someone'}</button>}
            </div>
            {adding && <AddPerson event={d} onDone={async () => { setAdding(false); await refresh(); }} />}
            {regs.length === 0 ? <EmptyState compact icon="contact" title={d.registrations.length ? 'Nobody matches' : 'No registrations yet'} line={d.registrations.length ? 'Try another search.' : e.status === 'draft' ? 'Publish the event and share the link.' : 'Share the event page link.'} /> : (
              <div className="table-wrap">
                <table>
                  <caption className="sr-only">Registrations</caption>
                  <thead><tr><th scope="col">Person</th><th scope="col">Status</th><th scope="col" className={m.hideSm}>Ticket</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>
                    {regs.map((r) => (
                      <tr key={r.id}>
                        <td className="wrap"><strong>{r.name}</strong><div className="muted small">{r.email}{r.phone ? ` · ${r.phone}` : ''}</div>
                          {Object.keys(r.answers || {}).length > 0 && <div className="muted small">{Object.entries(r.answers).map(([k, v]) => `${qLabel(k)}: ${v}`).join(' · ')}</div>}</td>
                        <td><span className={`badge ${REG_STATUS[r.status].badge}`}>{REG_STATUS[r.status].label}</span>
                          {r.checked_in_at && <div className="muted small">In at {time(r.checked_in_at)}</div>}</td>
                        <td className={`wrap ${m.hideSm}`}>{r.ticket || 'Free'}{Number(r.amount) > 0 && <div className="muted small">{money(r.amount, r.currency)} · {r.payment === 'paid' ? 'Paid' : 'Pay later'}</div>}</td>
                        <td className="row-actions">
                          {canEdit && r.status === 'waitlisted' && <button className="small" disabled={busy} onClick={() => act(() => rpc('marketing', 'event_registration_action', { p_id: r.id, p_action: 'promote' }), `${r.name} moved in`)}>Move in</button>}
                          {canEdit && r.status === 'registered' && Number(r.amount) > 0 && (r.payment === 'paid'
                            ? <button className="small ghost" disabled={busy} onClick={() => act(() => rpc('marketing', 'event_registration_action', { p_id: r.id, p_action: 'mark_unpaid' }))}>Mark unpaid</button>
                            : <button className="small" disabled={busy} onClick={() => act(() => rpc('marketing', 'event_registration_action', { p_id: r.id, p_action: 'mark_paid' }), 'Marked paid')}>Mark paid</button>)}
                          {canEdit && r.status !== 'cancelled' && !e.ended && <button className="small ghost" disabled={busy} aria-label={`Cancel ${r.name}`}
                            onClick={async () => { if ((await confirmDialog(`Cancel ${r.name}'s registration? They get an email, and the next person on the waitlist moves in.`))) act(() => rpc('marketing', 'event_registration_action', { p_id: r.id, p_action: 'cancel' }), 'Registration cancelled'); }}>Cancel</button>}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </>
        )}

        {tab === 'checkin' && (
          <CheckIn regs={live} busy={busy} canEdit={d.can_edit} code={code} setCode={setCode} onCode={() => checkIn(null)} onTap={(r, undo) => checkIn(r, undo)} />
        )}

        {tab === 'after' && <FollowUp event={d} lists={lists} noShows={noShows} onDone={refresh} />}
      </div>
    </Drawer>
  );
}

function CheckIn({ regs, busy, canEdit, code, setCode, onCode, onTap }: {
  regs: Reg[]; busy: boolean; canEdit: boolean; code: string; setCode: (v: string) => void; onCode: () => void; onTap: (r: Reg, undo: boolean) => void;
}) {
  const [q, setQ] = useState('');
  const term = q.trim().toLowerCase();
  const shown = regs.filter((r) => !term || `${r.name} ${r.email} ${r.code}`.toLowerCase().includes(term));
  const inCount = regs.filter((r) => r.checked_in_at).length;
  const onKey = (ev: KeyboardEvent<HTMLInputElement>) => { if (ev.key === 'Enter' && code.trim()) { ev.preventDefault(); onCode(); } };
  return (
    <div className="stack">
      {canEdit && (
        <label>Ticket code<input value={code} onChange={(ev) => setCode(ev.target.value)} onKeyDown={onKey} autoComplete="off" autoCapitalize="off" spellCheck={false}
          placeholder="Scan the QR code or type the code, then press Enter" />
          <span className="muted small">A QR scanner types the code for you. People without their ticket can be found by name below.</span></label>
      )}
      <p className="small" role="status" aria-live="polite" style={{ margin: 0 }}><strong>{inCount}</strong> of {regs.length} checked in</p>
      <input type="search" value={q} onChange={(ev) => setQ(ev.target.value)} placeholder="Find by name or email" aria-label="Find a person to check in" />
      {shown.length === 0 ? <EmptyState compact icon="contact" title="Nobody to show" line={regs.length ? 'Try another search.' : 'Nobody is registered yet.'} /> : (
        <ul className={m.checklist} style={{ listStyle: 'none', padding: 0, margin: 0, display: 'grid', gap: 6 }}>
          {shown.map((r) => (
            <li key={r.id} className={m.row} style={{ justifyContent: 'space-between', border: '1px solid var(--border)', borderRadius: 12, padding: '10px 12px', gap: 8 }}>
              <span><strong>{r.name}</strong><span className="muted small"> · {r.ticket || 'Free'}{Number(r.amount) > 0 && r.payment !== 'paid' ? ` · to pay ${money(r.amount, r.currency)}` : ''}</span>
                {r.checked_in_at && <div className="muted small">In at {time(r.checked_in_at)}{r.checked_in_by ? ` by ${r.checked_in_by}` : ''}</div>}</span>
              {canEdit && (r.checked_in_at
                ? <button className="small ghost" disabled={busy} onClick={() => onTap(r, true)} aria-label={`Undo check-in for ${r.name}`}>Undo</button>
                : <button className="small primary" disabled={busy} onClick={() => onTap(r, false)} aria-label={`Check in ${r.name}`}><Icon name="check" size={14} /> Check in</button>)}
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}

function AddPerson({ event, onDone }: { event: Detail; onDone: () => void }) {
  const active = event.tickets.filter((t) => t.is_active !== false);
  const [f, setF] = useState({ name: '', email: '', phone: '', ticket_id: active[0]?.id || '' });
  const [answers, setAnswers] = useState<Record<string, string>>({});
  const [err, setErr] = useState('');
  const { busy, run } = useSubmit();
  const save = (ev: FormEvent) => {
    ev.preventDefault();
    return run(async () => {
      setErr('');
      try {
        const r = await rpc<{ status: string }>('marketing', 'event_add_registration', { p_event: event.event.id, p_data: { ...f, ticket_id: f.ticket_id || null, answers } });
        toast.success(r.status === 'waitlisted' ? 'Added to the waitlist (the event is full)' : 'Registered and emailed');
        onDone();
      } catch (ex: any) { setErr(ex.message); }
    });
  };
  return (
    <form className="card stack" onSubmit={save}>
      <div className="form-grid">
        <label>Name<input required maxLength={200} value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} /></label>
        <label>Email<input required type="email" maxLength={254} value={f.email} onChange={(e) => setF({ ...f, email: e.target.value })} /></label>
        <label>Phone<input maxLength={40} value={f.phone} onChange={(e) => setF({ ...f, phone: e.target.value })} /></label>
        {active.length > 1 && <label>Ticket<select value={f.ticket_id} onChange={(e) => setF({ ...f, ticket_id: e.target.value })}>{active.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}</select></label>}
      </div>
      {event.event.questions.map((x) => (
        <label key={x.id}>{x.label}{x.required ? '' : ' (optional)'}
          {x.type === 'choice' || x.type === 'yes_no'
            ? <select required={x.required} value={answers[x.id] || ''} onChange={(e) => setAnswers({ ...answers, [x.id]: e.target.value })}>
                <option value="">Choose</option>{(x.type === 'yes_no' ? ['Yes', 'No'] : x.options || []).map((o) => <option key={o} value={o}>{o}</option>)}</select>
            : <input required={x.required} maxLength={1000} value={answers[x.id] || ''} onChange={(e) => setAnswers({ ...answers, [x.id]: e.target.value })} />}
        </label>
      ))}
      {err && <p className="error" role="alert">{err}</p>}
      <button className="primary" disabled={busy} style={{ justifySelf: 'start' }}>{busy ? 'Adding…' : 'Add and email their ticket'}</button>
    </form>
  );
}

function FollowUp({ event, lists, noShows, onDone }: { event: Detail; lists: Overview['lists']; noShows: number; onDone: () => void }) {
  const e = event.event;
  const [who, setWho] = useState<'attended' | 'no_show' | 'everyone'>(e.ended ? 'attended' : 'everyone');
  const [action, setAction] = useState<'list' | 'leads'>('list');
  const [listId, setListId] = useState('');
  const [listName, setListName] = useState('');
  const { busy, run } = useSubmit();
  const count = who === 'attended' ? e.checked_in : who === 'no_show' ? noShows : e.registered;

  const go = () => run(async () => {
    try {
      const r = await rpc<any>('marketing', 'event_followup', { p_event: e.id, p_data: { who, action, list_id: listId || null, list_name: listName || null } });
      if (r.action === 'list') toast.success(`${r.added} added to the list`, { detail: r.matched > r.added ? `${r.matched - r.added} were already on it` : undefined });
      else toast.success(`${r.created} new leads in the CRM`, { detail: r.skipped ? `${r.skipped} skipped because they are already a contact or an open lead` : undefined });
      onDone();
    } catch (ex: any) { toast.error('Follow-up didn’t run', { detail: ex.message }); }
  });

  return (
    <div className="stack">
      {!e.ended && <p className="muted small" style={{ margin: 0 }}>Attended and no-shows are known once the event ends. Until then you can follow up with everyone registered.</p>}
      {e.followup_sent_at && <p className="muted small" style={{ margin: 0 }}>Last follow-up {time(e.followup_sent_at)}.</p>}
      <div>
        <span className="small">Who</span>
        <Segmented label="Who to follow up" value={who} onChange={setWho}
          options={[{ value: 'attended', label: `Attended ${e.checked_in}`, disabled: !e.ended }, { value: 'no_show', label: `No-shows ${noShows}`, disabled: !e.ended }, { value: 'everyone', label: `Everyone ${e.registered}` }]} />
      </div>
      <div>
        <span className="small">What to do</span>
        <Segmented label="Follow-up action" value={action} onChange={setAction}
          options={[{ value: 'list', label: 'Add to a marketing list' }, { value: 'leads', label: 'Create CRM leads' }]} />
      </div>
      {action === 'list' && (
        <div className="form-grid">
          <label>List<select value={listId} onChange={(ev) => setListId(ev.target.value)}>
            <option value="">A new list</option>
            {lists.map((l) => <option key={l.id} value={l.id}>{l.name} ({l.members})</option>)}
          </select></label>
          {!listId && <label>New list name<input maxLength={120} value={listName} onChange={(ev) => setListName(ev.target.value)} placeholder={`${e.title} - ${who === 'no_show' ? 'no-shows' : who === 'attended' ? 'attended' : 'registered'}`} /></label>}
        </div>
      )}
      {action === 'leads' && <p className="muted small" style={{ margin: 0 }}>Uses the CRM import, so people who are already a contact or an open lead are skipped. Each lead gets the source "Event: {e.title}".</p>}
      {event.can_edit && <button className="primary" style={{ justifySelf: 'start' }} disabled={busy || count === 0} onClick={go}>
        {busy ? 'Working…' : action === 'list' ? `Add ${count} to the list` : `Create leads from ${count}`}</button>}
    </div>
  );
}
