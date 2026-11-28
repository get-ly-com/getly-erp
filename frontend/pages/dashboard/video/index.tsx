import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import ErrorNotice from '@/components/ErrorNotice';
import MeetingOutcome from '@/components/MeetingOutcome';
import MeetingsNav from '@/components/MeetingsNav';
import Modal from '@/components/Modal';
import { dayLabel } from '@/components/SchedulerNav';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { api } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/video.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Meetings() {
  return <AppShell><MeetingsApp /></AppShell>;
}

function MeetingsApp() {
  const [setup, setSetup] = useState<any>(null);
  const [meetings, setMeetings] = useState<any[] | null>(null);
  const [past, setPast] = useState(false);
  const [editing, setEditing] = useState<any>(null);
  const [error, setError] = useState('');
  const [copied, setCopied] = useState('');
  const [outcome, setOutcome] = useState<any>(null);
  const [search, setSearch] = useState('');
  const [counts, setCounts] = useState<{ upcoming?: number; past?: number }>({});
  // Getly's own call room is used only when the server has LiveKit keys and the room functions exist.
  // Otherwise every button opens the meeting's Jitsi link exactly as before.
  const [getlyRoom, setGetlyRoom] = useState(false);

  useEffect(() => {
    let live = true;
    fetch('/api/meetings/token').then((r) => r.json()).then(async (j) => {
      if (!j?.livekit) return;
      try {
        await rpc('scheduler', 'meeting_room', { p_meeting: '00000000-0000-0000-0000-000000000000' });
      } catch (err: any) {
        if (err?.status === 501) return; // the room functions aren't there yet
      }
      if (live) setGetlyRoom(true);
    }).catch(() => undefined);
    return () => { live = false; };
  }, []);

  // Meetings from a Scheduler booking keep their Jitsi link: the customer already has it.
  const usesRoom = (meeting: any) => getlyRoom && !meeting.booking_id;
  const joinUrl = (meeting: any) => (usesRoom(meeting) ? `/dashboard/video/room/${meeting.id}` : meeting.room_url);

  const load = async () => {
    try {
      const [overview, rows] = await Promise.all([
        setup ? Promise.resolve(setup) : api.get('/api/scheduler/overview'),
        api.get(`/api/video/meetings${past ? '?past=true' : ''}`)
      ]);
      setSetup(overview);
      setMeetings(rows);
      setCounts((cur) => ({ ...cur, [past ? 'past' : 'upcoming']: rows.length }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, [past]);

  const { busy, run: once } = useSubmit();
  // The tab opens straight away so the browser doesn't block it, then goes to the new room.
  // It is cut off from this page so the room's site cannot reach back into it.
  const startNow = () => once(async () => {
    const tab = window.open('', '_blank');
    if (tab) tab.opener = null;
    try {
      const meeting = await api.post('/api/video/meetings/now', {});
      const url = joinUrl(meeting);
      if (tab) tab.location.href = url;
      else window.location.href = url;
      load();
    } catch (err: any) {
      tab?.close();
      setError(err.message);
    }
  });

  const cancel = (meeting: any) => once(async () => {
    if (!(await confirmDialog(`Cancel "${meeting.title}"? It moves to Past and cancelled.`))) return;
    try {
      await api.post(`/api/video/meetings/${meeting.id}/cancel`, {});
      toast.success(`"${meeting.title}" cancelled`);
      load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  // With the Getly room on, the link to share is the meeting's guest link (made on first copy).
  // People whose role can't make one get the members' room link instead.
  const shareUrl = async (meeting: any) => {
    if (!usesRoom(meeting)) return meeting.room_url;
    try {
      const link = await rpc<any>('scheduler', 'set_meeting_guest_link', { p_meeting: meeting.id, p_action: 'create' });
      if (link?.code && link.active) return `${window.location.origin}/meet/${link.code}`;
      toast.error('The guest link for this meeting is turned off', { detail: 'Turn it on from the meeting room to share it.' });
      return '';
    } catch {
      return `${window.location.origin}/dashboard/video/room/${meeting.id}`;
    }
  };

  const copyLink = async (meeting: any) => {
    const url = await shareUrl(meeting);
    if (!url) return;
    try {
      await navigator.clipboard.writeText(url);
      setCopied(meeting.id);
      setTimeout(() => setCopied((current) => (current === meeting.id ? '' : current)), 2000);
    } catch {
      window.prompt('Copy this link', url);
    }
  };

  const q = search.trim().toLowerCase();
  const shown = (meetings || []).filter((m) => !q || `${m.title} ${m.host_name || ''} ${(m.contacts || []).map((x: any) => x.name).join(' ')}`.toLowerCase().includes(q));
  const live = (meetings || []).filter((m) => m.is_live);
  const next = !past ? live[0] || (meetings || []).find((m) => m.status === 'scheduled') : null;
  const todayCount = (meetings || []).filter((m) => m.local_date === setup?.today && m.status === 'scheduled').length;
  const switchTab = (value: 'upcoming' | 'past') => { if ((value === 'past') !== past) { setMeetings(null); setSearch(''); setPast(value === 'past'); } };

  const canChange = (meeting: any) => setup?.can_edit && !meeting.booking_id && meeting.status === 'scheduled'
    && (setup.is_manager || meeting.host_id === setup.me);

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Meetings</h1>
          <p className="muted">Video calls with customers and your team, one click to join.</p>
        </div>
        {setup?.can_edit && (
          <div className="row-actions">
            <button type="button" onClick={() => setEditing({ title: '', date: setup.today, time: '', duration_minutes: '30', notes: '', contacts: [] })}>Schedule a meeting</button>
            <button type="button" disabled={busy} aria-busy={busy || undefined} className="primary" onClick={startNow}><Icon name="meetings" size={16} />{busy ? 'Starting…' : 'Start now'}</button>
          </div>
        )}
      </div>
      <MeetingsNav />
      {error && <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} />}
      {meetings === null && !past && !error && <Skeleton height={64} radius={12} />}

      {next && (
        <section className={`${s.next} ${next.is_live ? s.live : ''}`} aria-label="Your next meeting">
          <div>
            <h2>{next.is_live ? <span className={s.livePill}>Live now</span> : 'Next up:'} {next.title}</h2>
            <p>{dayLabel(next.local_date, true)} at {next.start_time} · {next.duration_minutes} min
              {live.length > 1 ? ` · ${live.length} meetings are live` : ''}{todayCount ? ` · ${todayCount} today` : ''}</p>
          </div>
          <a className="button always" href={joinUrl(next)} target="_blank" rel="noopener noreferrer" aria-label={`Join ${next.title} (opens in a new tab)`}><Icon name="meetings" size={16} />Join</a>
        </section>
      )}

      {meetings && !past && meetings.length > 0 && (
        <div className="stats" aria-label="Meeting summary">
          <div className="card"><div className="stat-label">Live now</div><div className="stat-value">{meetings.filter((m) => m.is_live).length}</div></div>
          <div className="card"><div className="stat-label">Today</div><div className="stat-value">{meetings.filter((m) => m.local_date === setup?.today && m.status === 'scheduled').length}</div></div>
          <div className="card"><div className="stat-label">Coming up</div><div className="stat-value">{meetings.filter((m) => m.status === 'scheduled').length}</div></div>
          <div className="card"><div className="stat-label">With customers</div><div className="stat-value">{meetings.filter((m) => m.contacts?.length > 0).length}</div></div>
        </div>
      )}

      <div className={s.filters}>
        <Segmented label="Which meetings" value={past ? 'past' : 'upcoming'} onChange={switchTab}
          options={[
            { value: 'upcoming', label: counts.upcoming === undefined ? 'Upcoming' : `Upcoming ${counts.upcoming}` },
            { value: 'past', label: counts.past === undefined ? 'Past and cancelled' : `Past and cancelled ${counts.past}` }
          ]} />
        {meetings && meetings.length > 0 && (
          <input type="search" aria-label="Search meetings" placeholder="Search title, host or contact" value={search} onChange={(e) => setSearch(e.target.value)} />
        )}
        {q && <button type="button" className="small ghost" onClick={() => setSearch('')}>Clear search</button>}
      </div>
      <p className="sr-only" role="status" aria-live="polite">
        {meetings === null ? '' : q ? `${shown.length} of ${meetings.length} meetings match` : `${meetings.length} meetings`}{copied ? '. Link copied' : ''}
      </p>
      {meetings && meetings.length > 0 && shown.length === 0 && (
        <div className="card"><EmptyState icon="meetings" title="No meetings match" line="Try another title, host or contact name." action={{ label: 'Clear search', onClick: () => setSearch('') }} /></div>
      )}

      {meetings === null && (
        <div className={s.meetings} aria-busy="true">
          {[0, 1, 2].map((n) => (
            <div key={n} className={s.meetingCard}>
              <Skeleton width={64} height={56} radius={8} />
              <div className={s.skeletonText}><Skeleton width="40%" height={15} /><Skeleton width="65%" height={12} /></div>
              <Skeleton width={72} height={34} radius={8} />
            </div>
          ))}
        </div>
      )}

      {meetings?.length === 0 && (
        <div className="card">
          {past
            ? <EmptyState icon="meetings" title="No past meetings yet" line="Meetings you've held or cancelled will show here." />
            : <EmptyState icon="meetings" title="No meetings coming up"
                line="Start a call now and share the link, or schedule one for later."
                action={setup?.can_edit ? { label: 'Start now', onClick: startNow } : undefined}
                secondary={setup?.can_edit ? { label: 'Schedule a meeting', onClick: () => setEditing({ title: '', date: setup.today, time: '', duration_minutes: '30', notes: '', contacts: [] }) } : undefined} />}
        </div>
      )}

      {shown.length > 0 && (
        <div className={s.meetings}>
          {shown.map((meeting) => {
            const date = new Date(`${meeting.local_date}T00:00:00Z`);
            return (
              <article key={meeting.id} className={`${s.meetingCard} ${meeting.is_live ? s.live : ''} ${meeting.status === 'cancelled' ? s.cancelled : ''}`} aria-label={`${meeting.title}, ${meeting.local_date} at ${meeting.start_time}`}>
                <div className={s.dateTile} aria-hidden="true">
                  <small>{date.toLocaleDateString(undefined, { timeZone: 'UTC', month: 'short' })}</small>
                  <strong>{date.getUTCDate()}</strong>
                </div>
                <div className={s.meetingText}>
                  <h3>
                    {meeting.title}
                    {meeting.is_live && <span className={s.livePill}>Live now</span>}
                    {meeting.status === 'cancelled' && <span className="badge cancelled">cancelled</span>}
                    {meeting.booking_id && <span className="chip">From a booking</span>}
                  </h3>
                  <span>
                    {dayLabel(meeting.local_date, true)} at {meeting.start_time} · {meeting.duration_minutes} min
                    {setup ? ` · ${setup.settings.time_zone}` : ''}
                  </span>
                  <span>
                    {meeting.host_name ? `Hosted by ${meeting.host_name}` : ''}
                    {meeting.contacts.length > 0 && <>{meeting.host_name ? ' · with ' : 'With '}
                      {meeting.contacts.map((contact: any, i: number) => (
                        <span key={contact.id}>{i > 0 && ', '}<Link href={`/dashboard/crm/contact/${contact.id}`}>{contact.name}</Link></span>
                      ))}</>}
                  </span>
                </div>
                {meeting.status === 'scheduled' && (
                  <div className={s.meetingActions}>
                    {canChange(meeting) && !past && (
                      <>
                        <button type="button" className="ghost small" aria-label={`Edit ${meeting.title}`} onClick={() => setEditing({ ...meeting, date: meeting.local_date, time: meeting.start_time, duration_minutes: String(meeting.duration_minutes) })}>Edit</button>
                        <button type="button" className="ghost small danger" disabled={busy} aria-label={`Cancel ${meeting.title}`} onClick={() => cancel(meeting)}>Cancel</button>
                      </>
                    )}
                    <button type="button" className="small always" aria-label={`Record ${meeting.title}`} onClick={() => setOutcome({ ...meeting, record: true })} title="Record the call from this browser, then get a transcript and notes"><Icon name="meetings" size={14} />Record</button>
                    <button type="button" className="small always" aria-label={`Notes and actions for ${meeting.title}`} onClick={() => setOutcome(meeting)}><Icon name="docs" size={14} />Notes and actions</button>
                    <button type="button" className="small always" onClick={() => copyLink(meeting)} aria-label={copied === meeting.id ? 'Link copied' : `Copy the link to ${meeting.title}`}>
                      <Icon name={copied === meeting.id ? 'check' : 'copy'} size={14} />{copied === meeting.id ? 'Copied' : usesRoom(meeting) ? 'Copy guest link' : 'Copy link'}
                    </button>
                    <a className="button always" href={joinUrl(meeting)} target="_blank" rel="noopener noreferrer" aria-label={`Join ${meeting.title} (opens in a new tab)`}><Icon name="meetings" size={16} />Join</a>
                  </div>
                )}
              </article>
            );
          })}
        </div>
      )}

      {getlyRoom
        ? <p className="muted small">Calls run in Getly Meetings, in the browser. Guests join from the meeting&apos;s guest link with no account, so share it only with the people you invite. Video bookings from <Link href="/dashboard/scheduler">Scheduler</Link> show here too and keep their Jitsi Meet link.</p>
        : <p className="muted small">Calls run on Jitsi Meet, a free video service. Anyone with a meeting&apos;s link can join, so share it only with the people you invite. Video bookings from <Link href="/dashboard/scheduler">Scheduler</Link> show here too.</p>}

      {outcome && <MeetingOutcome meeting={outcome} record={!!outcome.record} onClose={() => setOutcome(null)} />}
      {editing && setup && <MeetingForm initial={editing} timeZone={setup.settings.time_zone} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}


function MeetingForm({ initial, timeZone, onClose, onSaved }: { initial: any; timeZone: string; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState<any>(initial);
  const [search, setSearch] = useState('');
  const [found, setFound] = useState<any[]>([]);
  const [error, setError] = useState('');
  const set = (field: string, value: any) => setForm({ ...form, [field]: value });

  useEffect(() => {
    if (search.trim().length < 2) return setFound([]);
    const timer = setTimeout(() => {
      api.get(`/api/video/contacts?search=${encodeURIComponent(search.trim())}`).then(setFound).catch(() => setFound([]));
    }, 250);
    return () => clearTimeout(timer);
  }, [search]);

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const body = { ...form, contact_ids: form.contacts.map((contact: any) => contact.id) };
        if (form.id) await api.put(`/api/video/meetings/${form.id}`, body);
        else await api.post('/api/video/meetings', body);
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={form.id ? 'Edit meeting' : 'Schedule a meeting'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Title<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
          <label>Date<input type="date" required value={form.date} onChange={(e) => set('date', e.target.value)} /></label>
          <label>Time ({timeZone})<input type="time" required value={form.time} onChange={(e) => set('time', e.target.value)} /></label>
          <label>Length (minutes)<input type="number" min={5} max={720} required value={form.duration_minutes} onChange={(e) => set('duration_minutes', e.target.value)} /></label>
        </div>
        <div style={{ marginTop: 12 }}>
          <div className="stat-label">Invite CRM contacts</div>
          <div className="crm-search" style={{ width: '100%' }}>
            <input aria-label="Search contacts" placeholder="Search contacts" value={search} onChange={(e) => setSearch(e.target.value)} />
            {found.length > 0 && (
              <div className="crm-results">
                {found.filter((contact) => !form.contacts.some((c: any) => c.id === contact.id)).map((contact) => (
                  <button type="button" key={contact.id} className="bell-item" onClick={() => { set('contacts', [...form.contacts, contact]); setSearch(''); }}>
                    {contact.name}<small>{contact.email || ''}</small>
                  </button>
                ))}
              </div>
            )}
          </div>
          <div className="starters" style={{ marginTop: 8 }}>
            {form.contacts.map((contact: any) => (
              <span key={contact.id} className="badge">{contact.name} <button type="button" className="link" style={{ minWidth: 24, minHeight: 24 }} aria-label={`Remove ${contact.name}`}
                onClick={() => set('contacts', form.contacts.filter((c: any) => c.id !== contact.id))}>×</button></span>
            ))}
          </div>
          <p className="muted">The meeting is added to each contact's CRM timeline. We don't send invitations, so share the link with them yourself.</p>
        </div>
        <label style={{ marginTop: 12 }}>Notes<textarea rows={2} maxLength={2000} value={form.notes || ''} onChange={(e) => set('notes', e.target.value)} /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">{busy ? 'Saving…' : form.id ? 'Save' : 'Schedule'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
