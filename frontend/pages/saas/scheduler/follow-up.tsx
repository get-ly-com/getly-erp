import { useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import { SkeletonTable } from '@/components/Skeleton';
import EmptyState from '@/components/EmptyState';
import { BookingDetails } from '@/components/SchedulerForms';
import SchedulerNav, { LOCATIONS, dayLabel } from '@/components/SchedulerNav';
import { api } from '@/lib/api';
import { rpc } from '@/lib/db';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';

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
  const act = (work: () => Promise<any>) => once(async () => {
    try {
      await work();
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  if (!data || !lists) return <div className="stack"><SchedulerNav />{error ? <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} /> : <SkeletonTable rows={4} columns={5} />}</div>;
  const edit = data.can_edit;

  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head">
        <h1>Follow-up</h1>
        <select aria-label="Whose bookings" value={staff} onChange={(e) => setStaff(e.target.value)} style={{ width: 'auto' }}>
          <option value="">Everyone</option>
          {data.staff.filter((row: any) => row.set_up).map((row: any) => (
            <option key={row.user_id} value={row.user_id}>{row.user_id === data.me ? `${row.display_name} (me)` : row.display_name}</option>
          ))}
        </select>
      </div>
      <ErrorNotice message={error} />
      <p className="sr-only" role="status" aria-live="polite">{lists.to_remind.length} to remind, {lists.to_mark.length} to mark{busy ? ', saving' : ''}</p>

      <ReminderEmails onChanged={load} />

      <div className="card">
        <h2>Remind before the booking (next 2 days)</h2>
        <p className="muted">Bookings with an email are ticked off when the automatic reminder goes out. Call or message the rest yourself and tick them off.</p>
        <div className="table-wrap">
          <table>
            <thead><tr><th>When</th><th>Customer</th><th>How to reach them</th><th>Service</th><th>With</th><th>Reminded</th></tr></thead>
            <tbody>
              {lists.to_remind.length === 0 && <tr><td colSpan={6}><EmptyState compact tone="done" icon="bell" title="Nobody to remind" line="No bookings in the next 2 days need a reminder." /></td></tr>}
              {lists.to_remind.map((row: any) => (
                <tr key={row.id}>
                  <td>{dayLabel(row.local_date)} {row.start_time}</td>
                  <td><a href="#" onClick={(e) => { e.preventDefault(); setOpen(row); }}>{row.customer_name}</a></td>
                  <td className="wrap">
                    {row.customer_phone && <div><a href={`tel:${row.customer_phone}`}>{row.customer_phone}</a></div>}
                    {row.customer_email && <div><a href={`mailto:${row.customer_email}`}>{row.customer_email}</a></div>}
                    {!row.customer_phone && !row.customer_email && <span className="muted">No phone or email</span>}
                  </td>
                  <td>{row.service_name}<div className="muted">{LOCATIONS[row.location_type]}</div></td>
                  <td>{row.staff_name}</td>
                  <td>
                    <label className="check" style={{ marginTop: 0 }}>
                      <input type="checkbox" disabled={!edit} checked={!!row.reminded_at}
                        onChange={(e) => act(() => api.post(`/api/scheduler/bookings/${row.id}/reminded`, { done: e.target.checked }))} />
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
            <thead><tr><th>When</th><th>Customer</th><th>Service</th><th>With</th><th /></tr></thead>
            <tbody>
              {lists.to_mark.length === 0 && <tr><td colSpan={5}><EmptyState compact tone="done" icon="paid" title="Everything is marked" line="Every past booking says who came. Nice and tidy." /></td></tr>}
              {lists.to_mark.map((row: any) => (
                <tr key={row.id}>
                  <td>{dayLabel(row.local_date)} {row.start_time}</td>
                  <td><a href="#" onClick={(e) => { e.preventDefault(); setOpen(row); }}>{row.customer_name}</a></td>
                  <td>{row.service_name}</td>
                  <td>{row.staff_name}</td>
                  <td>
                    {edit && (
                      <div className="row-actions">
                        <button onClick={() => act(() => api.post(`/api/scheduler/bookings/${row.id}/attendance`, { value: 'attended' }))}>Attended</button>
                        <button className="danger" onClick={() => act(() => api.post(`/api/scheduler/bookings/${row.id}/attendance`, { value: 'no_show' }))}>No-show</button>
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

const KIND: Record<string, string> = { appointment: 'Appointment', recall: 'Recall' };
const STATUS: Record<string, string> = { queued: 'Waiting', sending: 'Sending', sent: 'Sent', failed: 'Failed' };
const when = (iso: string) => new Date(iso).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });

function ReminderEmails({ onChanged }: { onChanged: () => void }) {
  const [info, setInfo] = useState<any>(null);
  const [form, setForm] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = () => rpc('scheduler', 'reminder_overview').then((d: any) => {
    setInfo(d);
    setForm({ appointment_enabled: d.appointment_enabled, hours_before: String(d.hours_before), recall_enabled: d.recall_enabled, reply_to: d.reply_to || '',
      default_recall_months: d.default_recall_months == null ? '' : String(d.default_recall_months) });
  }).catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  if (!info || !form) return error ? <ErrorNotice message={error} /> : null;
  const manage = info.can_manage;
  const set = (field: string, value: any) => setForm({ ...form, [field]: value });
  const save = () => run(async () => {
    try {
      const d: any = await rpc('scheduler', 'reminder_settings_save', { p_data: form });
      setInfo(d);
      setError('');
      toast.success('Reminder settings saved');
      onChanged();
    } catch (err: any) {
      setError(err.message);
    }
  });
  const recallCount = Object.keys(info.recall || {}).length;

  return (
    <div className="card">
      <h2>Automatic reminder emails</h2>
      {!info.email_connected && <p className="muted">Email sending isn't connected yet, so nothing is sent until it is.</p>}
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
      {manage ? <div className="form-actions"><button className="primary" disabled={busy} onClick={save}>Save reminder settings</button></div>
        : <p className="muted">Only owners and admins can change these settings.</p>}

      <h3 style={{ marginTop: 16 }}>Recent reminder emails</h3>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Queued</th><th>Type</th><th>Customer</th><th>Booking</th><th>Status</th></tr></thead>
          <tbody>
            {info.emails.length === 0 && <tr><td colSpan={5}><EmptyState compact icon="bell" title="No reminder emails yet" line="They show here once reminders are switched on and a booking is due." /></td></tr>}
            {info.emails.map((row: any) => (
              <tr key={row.id}>
                <td>{when(row.created_at)}</td>
                <td>{KIND[row.kind]}</td>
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
