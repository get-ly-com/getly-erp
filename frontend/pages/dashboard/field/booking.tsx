import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import Icon from '@/components/Icon';
import { dayLabel } from '@/components/SchedulerNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import s from '@/styles/field.module.css';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function FieldBooking() {
  return <AppShell><BookingApp /></AppShell>;
}

const DAYS = [['1', 'Mon'], ['2', 'Tue'], ['3', 'Wed'], ['4', 'Thu'], ['5', 'Fri'], ['6', 'Sat'], ['7', 'Sun']];
const STATUS: Record<string, [string, string]> = {
  new: ['Needs a technician', 'waiting'], scheduled: ['Scheduled', 'approved'], travelling: ['On the way', 'approved'],
  on_site: ['On site', 'approved'], completed: ['Done', 'paid'], cancelled: ['Cancelled', 'declined']
};
type Win = { label: string; from: string; to: string };

const bookingLink = (key: string) => `${typeof window !== 'undefined' ? window.location.origin : ''}/book/field/${key}`;

function BookingApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<any>(null);
  const [formError, setFormError] = useState('');
  const [confirmNewLink, setConfirmNewLink] = useState(false);
  const { busy, run } = useSubmit();

  const fill = (result: any) => {
    setData(result);
    const st = result.settings;
    setForm({
      enabled: st.enabled, welcome: st.welcome || '', job_type_ids: (st.job_type_ids || []) as string[],
      days: (st.days || []).map(String) as string[], windows: (st.windows || []) as Win[],
      per_window: String(st.per_window), lead_hours: String(st.lead_hours), max_days_ahead: String(st.max_days_ahead), send_email: st.send_email
    });
  };
  const load = async () => {
    try {
      fill(await rpc('field', 'booking_setup'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const manager = !!data?.is_manager;
  const set = (key: string, value: any) => setForm((f: any) => ({ ...f, [key]: value }));
  const toggle = (key: 'days' | 'job_type_ids', value: string) =>
    set(key, form[key].includes(value) ? form[key].filter((x: string) => x !== value) : [...form[key], value]);
  const setWin = (i: number, change: Partial<Win>) => set('windows', form.windows.map((w: Win, n: number) => (n === i ? { ...w, ...change } : w)));

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        setFormError('');
        fill(await rpc('field', 'booking_save_settings', { p_data: form }));
        toast.success(form.enabled ? 'Online booking is on' : 'Settings saved', { detail: form.enabled ? 'Share the link with your customers' : 'The booking page stays closed' });
      } catch (err: any) {
        setFormError(err.message);
      }
    });
  };

  const newLink = () => run(async () => {
    try {
      await rpc('field', 'booking_new_link');
      setConfirmNewLink(false);
      toast.success('New link made', { detail: 'The old link no longer works' });
      await load();
    } catch (err: any) {
      toast.error('The link was not changed', { detail: err.message });
    }
  });

  const copy = async () => {
    try {
      await navigator.clipboard.writeText(bookingLink(data.settings.key));
      toast.success('Link copied');
    } catch {
      toast.error('Copy didn’t work', { detail: 'Select the link and copy it yourself' });
    }
  };

  const requests: any[] = data?.requests || [];
  const waiting = requests.filter((r) => r.status === 'new').length;
  const week: any[] = data?.week || [];
  const free = week.reduce((sum, w) => sum + Math.max(w.cap - w.used, 0), 0);

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Online booking</h1>
          <p className="muted">Customers pick a job type, a day and an arrival window from your link. Each request becomes a new job for you to assign on the dispatch board.</p>
        </div>
      </div>
      <ErrorNotice message={error} onRetry={() => load()} />
      {!data && !error && <SkeletonTable rows={4} columns={4} />}

      {data && (
        <>
          <div className={s.tiles}>
            <Stat label="Booking page" value={data.settings.enabled ? 'On' : 'Off'} note={data.settings.enabled ? 'Customers can book' : 'The link shows as closed'} tone={data.settings.enabled ? 'good' : 'warn'} />
            <Stat label="Waiting for a technician" value={<span className={s.num}>{waiting}</span>} note="Online requests not scheduled yet" tone={waiting ? 'warn' : undefined} />
            <Stat label="Free places next 7 days" value={<span className={s.num}>{free}</span>} note={`${data.settings.per_window} per arrival window`} />
          </div>

          <section className="card" style={{ display: 'grid', gap: 10 }}>
            <h2 style={{ margin: 0 }}>Your booking link</h2>
            <input readOnly value={bookingLink(data.settings.key)} onFocus={(e) => e.target.select()} aria-label="Booking link" />
            <div className="form-actions" style={{ marginTop: 0 }}>
              <button className="primary" onClick={copy}><Icon name="copy" size={15} /> Copy link</button>
              <a className="button ghost" href={bookingLink(data.settings.key)} target="_blank" rel="noopener noreferrer">Preview</a>
              {manager && (!confirmNewLink
                ? <button className="ghost" onClick={() => setConfirmNewLink(true)}>Make a new link</button>
                : <><span className="small">The old link will stop working. Go ahead?</span><button className="danger" disabled={busy} onClick={newLink}>Yes, new link</button><button onClick={() => setConfirmNewLink(false)}>Cancel</button></>)}
            </div>
            {!data.settings.enabled && <p className="muted small" style={{ margin: 0 }}>The page is switched off, so the link shows as not available until you turn it on below.</p>}
          </section>

          {form && (
            <form className="card" onSubmit={save} style={{ display: 'grid', gap: 14 }}>
              <h2 style={{ margin: 0 }}>Settings</h2>
              {!manager && <p className="muted small" style={{ margin: 0 }}>Only owners and admins can change these.</p>}
              <fieldset disabled={!manager} style={{ display: 'grid', gap: 14, border: 0, padding: 0, margin: 0 }}>
                <label className="check"><input type="checkbox" checked={form.enabled} onChange={(e) => set('enabled', e.target.checked)} /> Take bookings online</label>
                <label>Welcome message (optional)<textarea rows={2} maxLength={1000} value={form.welcome} onChange={(e) => set('welcome', e.target.value)} placeholder="Tell customers what to expect, for example that we call to confirm the time" /></label>

                <div>
                  <strong>Job types customers can book</strong>
                  <p className="muted small" style={{ margin: '2px 0 6px' }}>Leave all unticked to offer every active job type.</p>
                  {data.job_types.length === 0 ? <p className="muted small">No job types yet. Customers book a general service visit. <Link href="/dashboard/field/settings">Add job types</Link></p> : (
                    <div style={{ display: 'flex', flexWrap: 'wrap', gap: '6px 16px' }}>
                      {data.job_types.map((t: any) => (
                        <label key={t.id} className="check"><input type="checkbox" checked={form.job_type_ids.includes(t.id)} onChange={() => toggle('job_type_ids', t.id)} /> {t.name}</label>
                      ))}
                    </div>
                  )}
                </div>

                <div>
                  <strong>Days you take visits</strong>
                  <div style={{ display: 'flex', flexWrap: 'wrap', gap: '6px 16px', marginTop: 6 }}>
                    {DAYS.map(([value, label]) => (
                      <label key={value} className="check"><input type="checkbox" checked={form.days.includes(value)} onChange={() => toggle('days', value)} /> {label}</label>
                    ))}
                  </div>
                </div>

                <div style={{ display: 'grid', gap: 6 }}>
                  <strong>Arrival windows</strong>
                  {form.windows.map((w: Win, i: number) => (
                    <div key={i} style={{ display: 'grid', gridTemplateColumns: 'minmax(0, 2fr) minmax(90px, 1fr) minmax(90px, 1fr) auto', gap: 6, alignItems: 'end' }}>
                      <label>{i === 0 ? 'Name' : <span className="sr-only">Name</span>}<input required maxLength={40} value={w.label} onChange={(e) => setWin(i, { label: e.target.value })} /></label>
                      <label>{i === 0 ? 'From' : <span className="sr-only">From</span>}<input required type="time" value={w.from} onChange={(e) => setWin(i, { from: e.target.value })} /></label>
                      <label>{i === 0 ? 'To' : <span className="sr-only">To</span>}<input required type="time" value={w.to} onChange={(e) => setWin(i, { to: e.target.value })} /></label>
                      <button type="button" className="ghost small" aria-label={`Remove ${w.label || 'window'}`} disabled={form.windows.length === 1}
                        onClick={() => set('windows', form.windows.filter((_: Win, n: number) => n !== i))}><Icon name="x" size={14} /></button>
                    </div>
                  ))}
                  {form.windows.length < 6 && (
                    <button type="button" className="small ghost" style={{ justifySelf: 'start' }} onClick={() => set('windows', [...form.windows, { label: '', from: '', to: '' }])}>
                      <Icon name="plus" size={14} /> Add a window
                    </button>
                  )}
                </div>

                <div className="form-grid">
                  <label>Visits per window<input required type="number" min="1" max="100" value={form.per_window} onChange={(e) => set('per_window', e.target.value)} /></label>
                  <label>Notice needed (hours)<input required type="number" min="0" max="720" value={form.lead_hours} onChange={(e) => set('lead_hours', e.target.value)} /></label>
                  <label>Book up to (days ahead)<input required type="number" min="1" max="180" value={form.max_days_ahead} onChange={(e) => set('max_days_ahead', e.target.value)} /></label>
                </div>
                <p className="muted small" style={{ margin: 0 }}>Every job already in a window counts, whether it was booked online or by your team. Times are in {data.time_zone}.</p>
                <label className="check"><input type="checkbox" checked={form.send_email} onChange={(e) => set('send_email', e.target.checked)} /> Email the customer a confirmation with their visit link</label>
              </fieldset>
              <ErrorNotice message={formError} />
              {manager && <div className="form-actions" style={{ marginTop: 0 }}><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save settings'}</button></div>}
            </form>
          )}

          {week.length > 0 && (
            <section className="card">
              <h2 style={{ marginTop: 0 }}>Next 7 days</h2>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Day</th><th>Window</th><th className="num">Booked</th><th className="num">Free</th></tr></thead>
                  <tbody>
                    {week.map((w, i) => (
                      <tr key={i}>
                        <td>{dayLabel(w.date)}</td><td>{w.label} <span className="muted">{w.from} to {w.to}</span></td>
                        <td className={`num ${s.num}`}>{w.used}</td>
                        <td className={`num ${s.num}`}>{w.cap - w.used > 0 ? w.cap - w.used : <span className="badge declined">Full</span>}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </section>
          )}

          <section className="card">
            <h2 style={{ marginTop: 0 }}>Online requests</h2>
            {requests.length === 0 ? (
              <EmptyState compact icon="scheduler" title="No online bookings yet" line="Requests from your booking link show here and on the job list." />
            ) : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Job</th><th className={s.hidePhone}>Customer</th><th>Wanted</th><th>Status</th></tr></thead>
                  <tbody>
                    {requests.map((r) => (
                      <tr key={r.id}>
                        <td><Link href={`/dashboard/field/jobs/${r.id}`}><strong>{r.number}</strong></Link><div className="muted">{r.title}</div><div className={`muted ${s.phoneOnly}`} style={{ fontSize: 'var(--text-xs)' }}>{r.customer_name}</div></td>
                        <td className={s.hidePhone}>{r.customer_name}<div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{r.customer_phone}</div></td>
                        <td>{r.window_date ? <>{dayLabel(r.window_date)}<div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{r.window_from} to {r.window_to}</div></> : <span className="muted">Any time</span>}</td>
                        <td>
                          <span className={`badge ${STATUS[r.status]?.[1] || ''}`}>{STATUS[r.status]?.[0] || r.status}</span>
                          {r.technician && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{r.technician}</div>}
                          <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>Booked {formatDate(r.created_at)}</div>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>
        </>
      )}
    </div>
  );
}
