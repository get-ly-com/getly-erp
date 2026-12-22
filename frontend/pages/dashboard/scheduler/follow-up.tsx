import { useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import { SkeletonTable } from '@/components/Skeleton';
import EmptyState from '@/components/EmptyState';
import { ApprovalBar } from '@/components/BookingExtras';
import { BookingDetails } from '@/components/SchedulerForms';
import SchedulerNav, { LOCATIONS, dayLabel } from '@/components/SchedulerNav';
import { api } from '@/lib/api';
import { rpc } from '@/lib/db';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';
import Icon from '@/components/Icon';
import Stat from '@/components/ui/Stat';
import s from '@/styles/scheduler.module.css';

export default function FollowUp() {
  return <AppShell><FollowUpList /></AppShell>;
}

// Automatic reminder emails (appointment and recall), plus the lists to work through by hand:
// who still needs a reminder, and who still needs marking as attended or no-show.
function FollowUpList() {
  const [data, setData] = useState<any>(null);
  const [lists, setLists] = useState<any>(null);
  const [staff, setStaff] = useState('');
  const [open, setOpen] = useState<any>(null);
  const [error, setError] = useState('');
  const [query, setQuery] = useState('');
  const latest = useRef(0);

  useEffect(() => {
    Promise.all([api.get('/api/scheduler/overview'), api.get('/api/scheduler/services')])
      .then(([overview, services]) => setData({ ...overview, services }))
      .catch((err) => setError(err.message));
  }, []);

  const load = async () => {
    const mine = ++latest.current;
    try {
      const result = await api.get(`/api/scheduler/follow-up${staff ? `?staff=${staff}` : ''}`);
      if (mine !== latest.current) return;
      setLists(result);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, [staff]);

  const { busy, run: once } = useSubmit();
  // One action at a time, so a double click cannot repeat it
  const act = (work: () => Promise<any>, done?: string) => once(async () => {
    try {
      await work();
      await load();
      if (done) toast.success(done);
    } catch (err: any) {
      setError(err.message);
    }
  });

  if (!data || !lists) return <div className="stack"><SchedulerNav />{error ? <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} /> : <div role="status" aria-label="Loading follow-up"><SkeletonTable rows={4} columns={5} /></div>}</div>;
  const edit = data.can_edit;
  const needle = query.trim().toLowerCase();
  const matches = (row: any) => !needle || `${row.customer_name} ${row.service_name} ${row.staff_name}`.toLowerCase().includes(needle);
  const toRemind = lists.to_remind.filter(matches);
  const toMark = lists.to_mark.filter(matches);
  const toApprove = (lists.to_approve || []).filter(matches);
  const notReminded = lists.to_remind.filter((row: any) => !row.reminded_at).length;
  const clearFilters = () => { setQuery(''); setStaff(''); };

  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head">
        <div><h1>Follow-up</h1><p className="muted">Who to remind before their booking, and who to mark after it.</p></div>
      </div>
      {(notReminded > 0 || lists.to_mark.length > 0 || toApprove.length > 0) ? (
        <section className={s.attention} aria-labelledby="fu-attention">
          <h2 id="fu-attention"><Icon name="warn" size={16} />Needs attention</h2>
          <ul>
            {toApprove.length > 0 && <li><span className={s.num}>{toApprove.length}</span> {toApprove.length === 1 ? 'booking is' : 'bookings are'} waiting for your approval.</li>}
            {notReminded > 0 && <li><span className={s.num}>{notReminded}</span> {notReminded === 1 ? 'booking' : 'bookings'} in the next 2 days not reminded yet.</li>}
            {lists.to_mark.length > 0 && <li><span className={s.num}>{lists.to_mark.length}</span> past {lists.to_mark.length === 1 ? 'booking' : 'bookings'} not marked attended or no-show.</li>}
          </ul>
        </section>
      ) : <p className={s.headline}>All caught up: everyone is reminded and every past booking is marked.</p>}
      <div className="stats">
        <Stat label="Not reminded yet" value={<span className={s.num}>{notReminded}</span>} tone={notReminded ? 'warn' : 'good'} note="next 2 days" />
        <Stat label="To mark" value={<span className={s.num}>{lists.to_mark.length}</span>} tone={lists.to_mark.length ? 'warn' : 'good'} note="last 30 days" />
      </div>
      <div className={`${s.searchRow} ${s.phoneTargets}`} role="search">
        <input type="search" aria-label="Search by customer, service or staff" placeholder="Search customers" value={query} onChange={(e) => setQuery(e.target.value)} />
        <select aria-label="Whose bookings" value={staff} onChange={(e) => setStaff(e.target.value)} style={{ width: 'auto' }}>
          <option value="">Everyone</option>
          {data.staff.filter((row: any) => row.set_up).map((row: any) => (
            <option key={row.user_id} value={row.user_id}>{row.user_id === data.me ? `${row.display_name} (me)` : row.display_name}</option>
          ))}
        </select>
        {(needle || staff) && <button type="button" className="link" onClick={clearFilters}>Clear filters</button>}
      </div>
      <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} />
      <p className="sr-only" role="status" aria-live="polite">{toRemind.length} to remind, {toMark.length} to mark{busy ? ', saving' : ''}</p>

      {toApprove.length > 0 && (
        <div className="card">
          <h2>Waiting for your approval</h2>
          <p className="muted">The time is held until you answer.{lists.to_approve.some((row: any) => row.has_started) ? ' Customers are not emailed about times that have passed.' : ''}</p>
          <div className="table-wrap">
            <table>
              <thead><tr><th>When</th><th>Customer</th><th>Service</th><th className={s.hidePhone}>With</th><th><span className="sr-only">Answer</span></th></tr></thead>
              <tbody>
                {toApprove.map((row: any) => (
                  <tr key={row.id}>
                    <td>{dayLabel(row.local_date)} {row.start_time}{row.has_started && <div className="muted">Time has passed</div>}</td>
                    <td><a href="#" onClick={(e) => { e.preventDefault(); setOpen(row); }}>{row.customer_name}</a>{row.guests > 0 && <div className="muted">{row.guests + 1} people</div>}</td>
                    <td className="wrap">{row.service_name}</td>
                    <td className={s.hidePhone}>{row.staff_name}</td>
                    <td>{edit && <ApprovalBar booking={row} onDone={load} />}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}

      <ReminderEmails onChanged={load} />

      <div className="card">
        <h2>Remind before the booking (next 2 days)</h2>
        <p className="muted">Bookings with an email are ticked off when the automatic reminder goes out. Call or message the rest yourself and tick them off.</p>
        <div className="table-wrap">
          <table>
            <thead><tr><th>When</th><th>Customer</th><th>How to reach them</th><th className={s.hidePhone}>Service</th><th className={s.hidePhone}>With</th><th>Reminded</th></tr></thead>
            <tbody>
              {toRemind.length === 0 && <tr><td colSpan={6}>{needle && lists.to_remind.length ? <EmptyState compact icon="search" title="No matches" action={{ label: 'Clear filters', onClick: clearFilters }} />
                : <EmptyState compact tone="done" icon="bell" title="Nobody to remind" line="No bookings in the next 2 days need a reminder." />}</td></tr>}
              {toRemind.map((row: any) => (
                <tr key={row.id}>
                  <td>{dayLabel(row.local_date)} {row.start_time}</td>
                  <td><a href="#" onClick={(e) => { e.preventDefault(); setOpen(row); }}>{row.customer_name}</a></td>
                  <td className="wrap">
                    {row.customer_phone && <div><a href={`tel:${row.customer_phone}`}>{row.customer_phone}</a></div>}
                    {row.customer_email && <div><a href={`mailto:${row.customer_email}`}>{row.customer_email}</a></div>}
                    {!row.customer_phone && !row.customer_email && <span className="muted">No phone or email</span>}
                  </td>
                  <td className={s.hidePhone}>{row.service_name}<div className="muted">{LOCATIONS[row.location_type]}</div></td>
                  <td className={s.hidePhone}>{row.staff_name}</td>
                  <td>
                    <label className="check" style={{ marginTop: 0 }}>
                      <input type="checkbox" disabled={!edit || busy} checked={!!row.reminded_at} aria-label={`Reminded ${row.customer_name}`}
                        onChange={(e) => act(() => api.post(`/api/scheduler/bookings/${row.id}/reminded`, { done: e.target.checked }), e.target.checked ? `${row.customer_name} marked as reminded` : 'Reminder unmarked')} />
                      {row.reminded_at ? ' Done' : ' Not yet'}
                    </label>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>

      <div className="card">
        <h2>Did they come? (last 30 days)</h2>
        <p className="muted">Mark each past booking. No-shows go on the CRM contact's timeline and into Reports.</p>
        <div className="table-wrap">
          <table>
            <thead><tr><th>When</th><th>Customer</th><th className={s.hidePhone}>Service</th><th className={s.hidePhone}>With</th><th><span className="sr-only">Mark</span></th></tr></thead>
            <tbody>
              {toMark.length === 0 && <tr><td colSpan={5}>{needle && lists.to_mark.length ? <EmptyState compact icon="search" title="No matches" action={{ label: 'Clear filters', onClick: clearFilters }} />
                : <EmptyState compact tone="done" icon="paid" title="Everything is marked" line="Every past booking says who came. Nice and tidy." />}</td></tr>}
              {toMark.map((row: any) => (
                <tr key={row.id}>
                  <td>{dayLabel(row.local_date)} {row.start_time}</td>
                  <td><a href="#" onClick={(e) => { e.preventDefault(); setOpen(row); }}>{row.customer_name}</a></td>
                  <td className={s.hidePhone}>{row.service_name}</td>
                  <td className={s.hidePhone}>{row.staff_name}</td>
                  <td>
                    {edit && (
                      <div className={`row-actions ${s.phoneTargets}`}>
                        <button type="button" disabled={busy} aria-label={`${row.customer_name} attended`} onClick={() => act(() => api.post(`/api/scheduler/bookings/${row.id}/attendance`, { value: 'attended' }), `${row.customer_name} marked as attended`)}>Attended</button>
                        <button type="button" className="danger" disabled={busy} aria-label={`${row.customer_name} was a no-show`} onClick={() => act(() => api.post(`/api/scheduler/bookings/${row.id}/attendance`, { value: 'no_show' }), `${row.customer_name} marked as no-show`)}>No-show</button>
                      </div>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <p className="muted">Times are in {lists.time_zone}.</p>
      </div>

      {open && <BookingDetails booking={open} data={data} onClose={() => setOpen(null)} onSaved={load} />}
    </div>
  );
}

const KIND: Record<string, string> = {
  appointment: 'Reminder', recall: 'Recall', waiver: 'Form to sign', confirmation: 'Confirmation', requested: 'Request received',
  declined: 'Declined', moved: 'New time', cancelled: 'Cancelled', review: 'Review request'
};
const STATUS: Record<string, string> = { queued: 'Waiting', sending: 'Sending', sent: 'Sent', failed: 'Failed' };
const when = (iso: string) => new Date(iso).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });

function ReminderEmails({ onChanged }: { onChanged: () => void }) {
  const [info, setInfo] = useState<any>(null);
  const [form, setForm] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = () => rpc('scheduler', 'reminder_overview').then((d: any) => {
    setInfo(d);
    setForm({ appointment_enabled: d.appointment_enabled, hours_before: String(d.hours_before), recall_enabled: d.recall_enabled, confirm_enabled: d.confirm_enabled, review_enabled: d.review_enabled, reply_to: d.reply_to || '',
      default_recall_months: d.default_recall_months == null ? '' : String(d.default_recall_months) });
  }).catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  if (!info || !form) return error ? <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} /> : null;
  const manage = info.can_manage;
  const set = (field: string, value: any) => setForm({ ...form, [field]: value });
  const save = () => run(async () => {
    try {
      const d: any = await rpc('scheduler', 'reminder_settings_save', { p_data: form });
      setInfo(d);
      setError('');
      toast.success('Email settings saved');
      onChanged();
    } catch (err: any) {
      setError(err.message);
    }
  });
  const recallCount = Object.keys(info.recall || {}).length;

  return (
    <div className="card">
      <h2>Automatic emails to customers</h2>
      {!info.email_connected && <p className="muted">Email sending isn't connected yet, so nothing is sent until it is.</p>}
      <label className="check">
        <input type="checkbox" disabled={!manage} checked={Boolean(form.confirm_enabled)} onChange={(e) => set('confirm_enabled', e.target.checked)} />
        {' '}Email a confirmation when a booking is made, moved or cancelled, with a link to manage it
      </label>
      <label className="check">
        <input type="checkbox" disabled={!manage} checked={Boolean(form.review_enabled)} onChange={(e) => set('review_enabled', e.target.checked)} />
        {' '}Ask for a review after a booking is marked attended
      </label>
      <label className="check">
        <input type="checkbox" disabled={!manage} checked={form.appointment_enabled} onChange={(e) => set('appointment_enabled', e.target.checked)} />
        {' '}Email each customer before their booking
      </label>
      <div className="form-grid">
        <label>Hours before the booking
          <input type="number" min={1} max={168} disabled={!manage} value={form.hours_before} onChange={(e) => set('hours_before', e.target.value)} />
        </label>
        <label>Replies go to (optional)
          <input type="email" maxLength={254} disabled={!manage} placeholder="Your company email" value={form.reply_to} onChange={(e) => set('reply_to', e.target.value)} />
        </label>
      </div>
      <label className="check">
        <input type="checkbox" disabled={!manage} checked={form.recall_enabled} onChange={(e) => set('recall_enabled', e.target.checked)} />
        {' '}Email customers when it's time for their next visit (recall)
      </label>
      <div className="form-grid">
        <label>Default recall for new services (months, optional)
          <input type="number" min={1} max={60} disabled={!manage} placeholder="No default" value={form.default_recall_months} onChange={(e) => set('default_recall_months', e.target.value)} />
        </label>
      </div>
      <p className="muted">
        Recall uses each service's "Recall after (months)" on the Services page{recallCount ? `; ${recallCount} service${recallCount === 1 ? ' has' : 's have'} one set` : '; no service has one set yet'}.
        New services start with the default above; you can change or clear it per service.
        It goes out once, after a booking marked attended, unless the customer has already booked again.
        {info.booking_page ? ' The email links to your booking page.' : ' Turn on your booking page in Settings to include a booking link.'}
      </p>
      <ErrorNotice message={error} />
      {manage ? <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy} onClick={save}>{busy ? 'Saving…' : 'Save email settings'}</button></div>
        : <p className="muted">Only owners and admins can change these settings.</p>}

      <h3 style={{ marginTop: 16 }}>Recent emails</h3>
      <div className="table-wrap">
        <table>
          <thead><tr><th className={s.hidePhone}>Queued</th><th className={s.hidePhone}>Type</th><th>Customer</th><th>Booking</th><th>Status</th></tr></thead>
          <tbody>
            {info.emails.length === 0 && <tr><td colSpan={5}><EmptyState compact icon="bell" title="No emails yet" line="They show here once someone books with an email address." /></td></tr>}
            {info.emails.map((row: any) => (
              <tr key={row.id}>
                <td className={s.hidePhone}>{when(row.created_at)}</td>
                <td className={s.hidePhone}>{KIND[row.kind]}</td>
                <td className="wrap">{row.customer_name}<div className="muted">{row.to}</div></td>
                <td>{when(row.starts_at)}</td>
                <td><span className={`badge ${row.status === 'sent' || row.status === 'failed' ? row.status : 'waiting'}`}>{STATUS[row.status]}</span>{row.error && <div className="muted wrap">{row.error}</div>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </div>
  );
}
