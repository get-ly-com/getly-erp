import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import SchedulerNav from '@/components/SchedulerNav';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { toast } from '@/components/Toast';

// No-show guard (migration 5351): which coming bookings are likely to be missed and why, a waitlist that is offered
// any slot that frees up, and an optional automatic no-show mark (with the service's no-show fee) after a grace time.

export default function NoShowGuard() {
  return <AppShell><NoShowGuardApp /></AppShell>;
}

type Row = { id: string; starts_at: string; service: string; customer: string; phone: string | null; email: string | null;
  risk: 'high' | 'medium' | 'low'; score: number; reasons: string[]; action: string | null };
type Wait = { id: string; service: string; name: string; email: string | null; phone: string | null; from_date: string; to_date: string; status: string; offered_at: string | null; note: string | null };
type Board = { days: number; bookings: number; high: number; medium: number; settings: { auto_mark: boolean; grace_minutes: number };
  waitlist: Wait[]; services: { id: string; name: string }[]; rows: Row[] };

const today = () => new Date().toISOString().slice(0, 10);
const when = (iso: string) => new Date(iso).toLocaleString(undefined, { weekday: 'short', day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });
const BLANK = { service: '', name: '', email: '', phone: '', from: today(), to: today(), note: '' };

function NoShowGuardApp() {
  const [days, setDays] = useState(2);
  const [b, setB] = useState<Board | null>(null);
  const [error, setError] = useState('');
  const [showAll, setShowAll] = useState(false);
  const [form, setForm] = useState(BLANK);
  const [auto, setAuto] = useState(false);
  const [grace, setGrace] = useState(30);

  const load = useCallback(async () => {
    try {
      const d = await rpc<Board>('scheduler', 'noshow_board', { p_days: days });
      setB(d); setAuto(d.settings.auto_mark); setGrace(d.settings.grace_minutes); setError('');
    } catch (err: any) { setError(err.message); }
  }, [days]);
  useEffect(() => { load(); }, [load]);

  const addWait = async () => {
    if (!form.service || !form.name.trim() || (!form.email.trim() && !form.phone.trim())) {
      toast.error('Choose a service and give a name and an email or phone'); return;
    }
    try {
      await rpc('scheduler', 'appt_waitlist_add', { p_service: form.service, p_name: form.name, p_email: form.email, p_phone: form.phone,
        p_from: form.from, p_to: form.to, p_note: form.note });
      toast.success(`${form.name} is on the waitlist`);
      setForm(BLANK); load();
    } catch (err: any) { toast.error(err.message); }
  };
  const setWait = async (id: string, status: string) => {
    try { await rpc('scheduler', 'appt_waitlist_set', { p_id: id, p_status: status }); load(); }
    catch (err: any) { toast.error(err.message); }
  };
  const saveAuto = async () => {
    try {
      await rpc('scheduler', 'noshow_settings_save', { p_auto_mark: auto, p_grace_minutes: grace });
      toast.success(auto ? `Bookings not marked ${grace} minutes after they end will be marked no-show` : 'Automatic no-show is off');
    } catch (err: any) { toast.error(err.message); }
  };

  const head = (
    <div className="page-head"><div>
      <h1>No-show guard</h1>
      <p className="muted">See which coming bookings are likely to be missed and why, so you can confirm or ask for a deposit. People on the waitlist are messaged as soon as a slot frees up.</p>
    </div></div>
  );
  if (error) return <div className="stack"><SchedulerNav />{head}<ErrorNotice title="No-show guard didn’t load" message={error} onRetry={load} /></div>;
  if (!b) return <div className="stack"><SchedulerNav />{head}<SkeletonTable rows={5} columns={5} /></div>;

  const rows = showAll ? b.rows : b.rows.filter((r) => r.risk !== 'low');
  return (
    <div className="stack">
      <SchedulerNav />
      {head}

      <div className="card stack">
        <div className="row" style={{ justifyContent: 'space-between', alignItems: 'baseline', flexWrap: 'wrap', gap: 12 }}>
          <h3 style={{ margin: 0 }}>Coming bookings at risk</h3>
          <div className="row" style={{ gap: 12 }}>
            <select value={days} onChange={(e) => setDays(Number(e.target.value))} aria-label="How far ahead">
              <option value={1}>Next 24 hours</option><option value={2}>Next 2 days</option><option value={7}>Next 7 days</option><option value={14}>Next 14 days</option>
            </select>
            <label><input type="checkbox" checked={showAll} onChange={(e) => setShowAll(e.target.checked)} /> Show low risk too</label>
          </div>
        </div>
        <p className="muted">{b.bookings} booking{b.bookings === 1 ? '' : 's'} · {b.high} high risk · {b.medium} medium</p>
        {rows.length === 0 ? (
          <EmptyState title="Nothing looks risky" line="None of the coming bookings has a history of no-shows or late cancels." />
        ) : (
          <div className="table-wrap"><table>
            <thead><tr><th>When</th><th>Customer</th><th>Service</th><th>Risk</th><th>Why</th><th>What to do</th></tr></thead>
            <tbody>{rows.map((r) => (
              <tr key={r.id}>
                <td>{when(r.starts_at)}</td>
                <td>{r.customer}{(r.phone || r.email) && <div className="muted small">{r.phone || r.email}</div>}</td>
                <td>{r.service}</td>
                <td><span className={`badge ${r.risk === 'high' ? 'badge-danger' : r.risk === 'medium' ? 'badge-warning' : ''}`}>{r.risk}</span></td>
                <td>{r.reasons.length ? r.reasons.join(' · ') : <span className="muted">Regular customer</span>}</td>
                <td>{r.action || <span className="muted">—</span>}</td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </div>

      <div className="card stack">
        <h3 style={{ margin: 0 }}>Waitlist</h3>
        <p className="muted">When a booking for the same service on one of their days is cancelled, they get an email or text with your booking link straight away.</p>
        <div className="row" style={{ gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
          <select value={form.service} onChange={(e) => setForm({ ...form, service: e.target.value })} aria-label="Service">
            <option value="">Service…</option>{b.services.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
          </select>
          <input placeholder="Name" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} />
          <input placeholder="Email" type="email" value={form.email} onChange={(e) => setForm({ ...form, email: e.target.value })} />
          <input placeholder="Phone" value={form.phone} onChange={(e) => setForm({ ...form, phone: e.target.value })} />
          <label>From <input type="date" value={form.from} min={today()} onChange={(e) => setForm({ ...form, from: e.target.value })} /></label>
          <label>To <input type="date" value={form.to} min={form.from} onChange={(e) => setForm({ ...form, to: e.target.value })} /></label>
          <button className="primary" onClick={addWait}>Add to waitlist</button>
        </div>
        {b.waitlist.length === 0 ? <p className="muted">Nobody is waiting.</p> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Name</th><th>Service</th><th>Days</th><th>Status</th><th /></tr></thead>
            <tbody>{b.waitlist.map((w) => (
              <tr key={w.id}>
                <td>{w.name}<div className="muted small">{w.email || w.phone}</div></td>
                <td>{w.service}</td>
                <td>{formatDate(w.from_date)}{w.to_date !== w.from_date && ` – ${formatDate(w.to_date)}`}</td>
                <td>{w.status === 'offered' ? `Offered a slot ${w.offered_at ? when(w.offered_at) : ''}` : 'Waiting'}</td>
                <td className="row" style={{ gap: 8 }}>
                  <button onClick={() => setWait(w.id, 'booked')}>Booked</button>
                  <button className="link" onClick={() => setWait(w.id, 'removed')}>Remove</button>
                </td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </div>

      <div className="card stack">
        <h3 style={{ margin: 0 }}>Automatic no-show</h3>
        <p className="muted">If nobody marks a booking as attended or no-show, mark it no-show after the grace time and raise the service’s no-show fee, as if you had done it. Only bookings after you turn this on are touched.</p>
        <div className="row" style={{ gap: 16, alignItems: 'end', flexWrap: 'wrap' }}>
          <label><input type="checkbox" checked={auto} onChange={(e) => setAuto(e.target.checked)} /> Mark no-shows for me</label>
          <label>Minutes after the booking ends{' '}
            <input type="number" min={10} max={1440} value={grace} onChange={(e) => setGrace(Number(e.target.value))} style={{ width: 90 }} />
          </label>
          <button onClick={saveAuto}>Save</button>
        </div>
      </div>
    </div>
  );
}
