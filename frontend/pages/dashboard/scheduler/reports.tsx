import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import SchedulerNav, { addDays, dayLabel } from '@/components/SchedulerNav';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { BarChart, ShareBar } from '@/components/ui/DataViz';
import { BookingTrend, BookingReviews, exportBookings } from '@/components/BookingReportExtras';
import { api } from '@/lib/api';
import { rpc } from '@/lib/db';
import s from '@/styles/scheduler.module.css';

export default function Reports() {
  return <AppShell><BookingReports /></AppShell>;
}

const percent = (value: number | null) => (value === null || value === undefined ? '—' : `${value}%`);
const count = (n: number) => new Intl.NumberFormat().format(n || 0);

type Preset = 'past30' | 'around' | 'past90' | 'custom';
const PRESETS: { value: Preset; label: string }[] = [
  { value: 'past30', label: 'Last 30 days' },
  { value: 'around', label: '30 days either side' },
  { value: 'past90', label: 'Last 90 days' },
  { value: 'custom', label: 'Custom' }
];

function BookingReports() {
  const [today, setToday] = useState('');
  const [preset, setPreset] = useState<Preset>('around');
  const [range, setRange] = useState<{ from: string; to: string } | null>(null);
  const [form, setForm] = useState({ from: '', to: '' });
  const [stats, setStats] = useState<any>(null);
  const [more, setMore] = useState<any>(null);
  const [loading, setLoading] = useState(false);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const [tries, setTries] = useState(0);

  const rangeFor = (choice: Preset, day: string) =>
    choice === 'past30' ? { from: addDays(day, -30), to: day }
      : choice === 'past90' ? { from: addDays(day, -90), to: day }
        : { from: addDays(day, -30), to: addDays(day, 30) };

  // Start with the last 30 days and the next 30, in the company's time zone
  useEffect(() => {
    api.get('/api/scheduler/overview').then((overview) => {
      setToday(overview.today);
      const start = rangeFor('around', overview.today);
      setForm(start);
      setRange(start);
    }).catch((err) => setError(err.message));
  }, [tries > 0 && !range ? tries : 0]);

  useEffect(() => {
    if (!range) return;
    setLoading(true);
    api.get(`/api/scheduler/stats?${new URLSearchParams(range)}`)
      .then((result) => { setStats(result); setError(''); })
      .catch((err) => setError(err.message))
      .finally(() => setLoading(false));
    rpc('scheduler', 'stats_more', { p_from: range.from, p_to: range.to }).then(setMore).catch(() => setMore(null));
  }, [range, tries]);

  const choose = (choice: Preset) => {
    setPreset(choice);
    if (choice !== 'custom' && today) {
      const next = rangeFor(choice, today);
      setForm(next);
      setRange(next);
    }
  };

  const download = async () => {
    if (!range || saving) return;
    setSaving(true);
    try { await exportBookings(range.from, range.to); setError(''); } catch (err: any) { setError(err.message); } finally { setSaving(false); }
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    setRange({ ...form });
  };

  const totals = stats?.totals;
  const all = totals ? Number(totals.booked) + Number(totals.cancelled) : 0;

  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head"><div><h1>Booking reports</h1><p className="muted">How bookings turn out, by service and by person.</p></div>
        <button type="button" disabled={!range || saving} onClick={download}>{saving ? 'Preparing…' : 'Download CSV'}</button></div>

      <div className={`card ${s.phoneTargets}`}>
        <Segmented label="Date range" value={preset} onChange={choose} options={PRESETS} />
        {preset === 'custom' && (
          <form className="sched-filters" onSubmit={submit} style={{ marginTop: 'var(--s-3)' }}>
            <label>From<input type="date" required value={form.from} onChange={(e) => setForm({ ...form, from: e.target.value })} /></label>
            <label>To<input type="date" required value={form.to} onChange={(e) => setForm({ ...form, to: e.target.value })} /></label>
            <button className="primary" disabled={loading} aria-busy={loading}>{loading ? 'Loading…' : 'Show'}</button>
          </form>
        )}
        {range && <p className="muted" style={{ margin: 'var(--s-2) 0 0' }}>{dayLabel(range.from, true)} to {dayLabel(range.to, true)}</p>}
      </div>

      <ErrorNotice message={error} onRetry={() => { setError(''); setTries((n) => n + 1); }} />
      <p className="sr-only" role="status" aria-live="polite">{totals && !loading ? `${totals.booked} booked, ${totals.cancelled} cancelled, ${totals.no_show} no-shows in these dates` : loading ? 'Loading report' : ''}</p>
      {(!stats || loading) && !error && <div role="status" aria-label="Loading report"><SkeletonStats count={4} /><SkeletonTable rows={4} columns={6} /></div>}

      {totals && !loading && (
        <>
          {Number(totals.not_marked) > 0 && (
            <section className={s.attention} aria-labelledby="rep-attention">
              <h2 id="rep-attention"><Icon name="warn" size={16} />Needs attention</h2>
              <p>{totals.not_marked === 1 ? '1 finished booking is' : `${count(totals.not_marked)} finished bookings are`} not marked attended or no-show, so the no-show rate is incomplete.{' '}
                <Link href="/dashboard/scheduler/follow-up">Mark them on Follow-up</Link>.</p>
            </section>
          )}

          <p className={s.headline}>
            {all === 0 ? 'No bookings in these dates.' : <><span className={s.num}>{count(totals.booked)}</span> booked, with a no-show rate of <span className={s.num}>{percent(stats.no_show_rate)}</span> and <span className={s.num}>{percent(stats.cancel_rate)}</span> cancelled.</>}
          </p>

          <div className="stats">
            <Stat label="Booked" value={<span className={s.num}>{count(totals.booked)}</span>} note={`${count(totals.upcoming)} still to come`} />
            <Stat label="Cancelled" value={<span className={s.num}>{count(totals.cancelled)}</span>} note={`${percent(stats.cancel_rate)} of all · ${count(totals.cancelled_by_customer)} by the customer`} />
            <Stat label="Attended" value={<span className={s.num}>{count(totals.attended)}</span>} tone="good" />
            <Stat label="No-shows" value={<span className={s.num}>{count(totals.no_show)}</span>} note={`${percent(stats.no_show_rate)} of marked bookings`} tone={Number(totals.no_show) > 0 ? 'warn' : undefined} />
          </div>
          <div className="stats">
            <Stat label="Still to mark" value={<span className={s.num}>{count(totals.not_marked)}</span>} tone={Number(totals.not_marked) > 0 ? 'warn' : 'good'} href="/dashboard/scheduler/follow-up" />
            <Stat label="Coming up" value={<span className={s.num}>{count(totals.upcoming)}</span>} />
            <Stat label="Booked online" value={<span className={s.num}>{count(totals.online)}</span>} />
            <Stat label="Moved by the customer" value={<span className={s.num}>{count(totals.moved_by_customer)}</span>} />
          </div>

          {all > 0 && (
            <div className="card">
              <ShareBar title="How bookings turned out" total={all} fmt={count} parts={[
                { label: 'Attended', amount: Number(totals.attended), tone: 'good' },
                { label: 'No-show', amount: Number(totals.no_show), tone: 'danger' },
                { label: 'Not marked', amount: Number(totals.not_marked), tone: 'warn' },
                { label: 'Coming up', amount: Number(totals.upcoming), tone: 'accent' },
                { label: 'Cancelled', amount: Number(totals.cancelled), tone: 'neutral' }
              ]} />
            </div>
          )}

          <BookingTrend months={more?.months} />
          <BookingReviews data={more} />

          <div className="card table-wrap">
            <h2>By service</h2>
            {stats.by_service.length > 0 && (
              <BarChart label="Bookings by service" fmt={count} axisFmt={count}
                summary={<>Hover or tab to a bar to see a service. The table below has every number.</>}
                rows={stats.by_service.map((row: any) => ({ key: row.name, label: row.name, value: Number(row.booked) }))} />
            )}
            {stats.by_service.length === 0 ? (
              <EmptyState compact icon="scheduler" title="No bookings in these dates" line="Try a wider date range."
                action={preset !== 'past90' ? { label: 'Show last 90 days', onClick: () => choose('past90') } : undefined} />
            ) : (
              <table>
                <thead><tr><th>Service</th><th className="num">Booked</th><th className={`num ${s.hidePhone}`}>Sessions</th><th className={`num ${s.hidePhone}`}>Cancelled</th><th className={`num ${s.hidePhone}`}>Attended</th><th className="num">No-shows</th></tr></thead>
                <tbody>
                  {stats.by_service.map((row: any) => (
                    <tr key={row.name}>
                      <td className="wrap">{row.name}{row.capacity > 1 && <div className="muted">Group of up to {row.capacity}</div>}</td>
                      <td className="num">{count(row.booked)}</td>
                      <td className={`num ${s.hidePhone}`}>{row.capacity > 1 ? count(row.sessions) : '—'}
                        {row.capacity > 1 && row.sessions > 0 && <div className="muted">{Math.round((100 * row.booked) / (row.sessions * row.capacity))}% full</div>}</td>
                      <td className={`num ${s.hidePhone}`}>{count(row.cancelled)}</td>
                      <td className={`num ${s.hidePhone}`}>{count(row.attended)}</td>
                      <td className="num">{count(row.no_show)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </div>

          <div className="card table-wrap">
            <h2>By person</h2>
            {stats.by_staff.length === 0 ? (
              <EmptyState compact icon="team" title="No bookings in these dates" line="Try a wider date range." />
            ) : (
              <table>
                <thead><tr><th>Person</th><th className="num">Booked</th><th className={`num ${s.hidePhone}`}>Cancelled</th><th className={`num ${s.hidePhone}`}>Attended</th><th className="num">No-shows</th></tr></thead>
                <tbody>
                  {stats.by_staff.map((row: any) => (
                    <tr key={row.name}>
                      <td className="wrap">{row.name}</td>
                      <td className="num">{count(row.booked)}</td>
                      <td className={`num ${s.hidePhone}`}>{count(row.cancelled)}</td>
                      <td className={`num ${s.hidePhone}`}>{count(row.attended)}</td>
                      <td className="num">{count(row.no_show)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
            <p className="muted">Counted by the booking's start date in {stats.time_zone}. Mark attended and no-show on the <Link href="/dashboard/scheduler/follow-up">Follow-up</Link> page.</p>
          </div>
        </>
      )}
    </div>
  );
}
