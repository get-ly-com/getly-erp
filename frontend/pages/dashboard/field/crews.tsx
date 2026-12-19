import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/field.module.css';

export default function FieldCrews() {
  return <AppShell><CrewsApp /></AppShell>;
}

const time = (value: string) => new Date(value).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });

// Named field crews: a team of technicians with a lead and an optional vehicle and equipment.
// Booking a job to a crew books the lead on the job and blocks every member's time.
function CrewsApp() {
  const manager = !!useAccount()?.isManager;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any | null>(null);
  const [booking, setBooking] = useState<any | null>(null);

  const load = async () => {
    try {
      setData(await rpc('field', 'crews_list'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Crews</h1>
          <p className="muted">Teams that go out together. Book a job to a crew and everyone in it is booked for that time.</p>
        </div>
        {manager && data?.technicians?.length > 1 && <button className="primary" onClick={() => setEditing({})}><Icon name="plus" size={16} /> New crew</button>}
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {!data ? (error ? null : <SkeletonTable rows={3} columns={4} />) : data.crews.length === 0 ? (
        <div className="card"><EmptyState icon="users" title="No crews yet"
          line={data.technicians.length > 1 ? 'Put two or more technicians together, pick a lead, and book jobs to the whole team.' : 'Add at least two technicians in Field settings first.'} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Crew</th><th>People</th><th className={s.hidePhone}>Vehicle and kit</th><th>Next jobs</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {data.crews.map((c: any) => (
                <tr key={c.id}>
                  <td><strong>{c.name}</strong>{!c.active && <span className="badge" style={{ marginLeft: 6 }}>Inactive</span>}
                    {c.notes && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{c.notes}</div>}</td>
                  <td>{c.members.map((m: any) => m.id === c.lead_id ? `${m.name} (lead)` : m.name).join(', ')}</td>
                  <td className={s.hidePhone}>{c.vehicle || <span className="muted">—</span>}{c.equipment && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{c.equipment}</div>}</td>
                  <td>{c.upcoming.length === 0 ? <span className="muted">None booked</span> : c.upcoming.slice(0, 3).map((j: any) => (
                    <div key={j.id} style={{ fontSize: 'var(--text-sm)' }}>{j.label} · {formatDate(j.starts_at)} {time(j.starts_at)}</div>))}</td>
                  <td className={s.rowActions}>
                    {c.active && <button className="small primary" onClick={() => setBooking(c)}>Book a job</button>}
                    {manager && <button className="small ghost" onClick={() => setEditing(c)} aria-label={`Edit ${c.name}`}>Edit</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {editing && <CrewForm crew={editing} technicians={data.technicians} onClose={() => setEditing(null)} onSaved={load} />}
      {booking && <BookCrew crew={booking} jobs={data.jobs} onClose={() => setBooking(null)} onSaved={load} />}
    </div>
  );
}

function CrewForm({ crew, technicians, onClose, onSaved }: { crew: any; technicians: any[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({
    name: crew.name || '', lead_id: crew.lead_id || '', vehicle: crew.vehicle || '', equipment: crew.equipment || '',
    notes: crew.notes || '', active: crew.active ?? true
  });
  const [members, setMembers] = useState<string[]>((crew.members || []).map((m: any) => m.id));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));
  const toggle = (id: string) => setMembers((current) => current.includes(id) ? current.filter((x) => x !== id) : [...current, id]);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('field', 'crew_save', { p_id: crew.id || null, p_data: { ...form, members } });
        toast.success(crew.id ? 'Crew saved' : 'Crew added', { detail: form.name });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const remove = () => run(async () => {
    if (!window.confirm(`Delete ${crew.name}? Jobs already booked stay with the lead; the other members are freed.`)) return;
    try {
      await rpc('field', 'crew_delete', { p_id: crew.id });
      toast.success('Crew deleted');
      await onSaved();
      onClose();
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <Modal title={crew.id ? 'Edit crew' : 'New crew'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={80} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="For example: Install team A" /></label>
          <label>Lead
            <select required value={form.lead_id} onChange={(e) => set('lead_id', e.target.value)}>
              <option value="">Choose…</option>
              {technicians.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
            </select>
          </label>
          <fieldset style={{ gridColumn: '1 / -1', border: 0, padding: 0, margin: 0 }}>
            <legend>Members</legend>
            <div style={{ display: 'flex', flexWrap: 'wrap', gap: '4px 16px' }}>
              {technicians.map((t) => (
                <label key={t.id} style={{ display: 'flex', alignItems: 'center', gap: 6, fontWeight: 'normal' }}>
                  <input type="checkbox" checked={members.includes(t.id) || t.id === form.lead_id} disabled={t.id === form.lead_id} onChange={() => toggle(t.id)} />
                  {t.name}
                </label>
              ))}
            </div>
          </fieldset>
          <label>Vehicle<input maxLength={120} value={form.vehicle} onChange={(e) => set('vehicle', e.target.value)} placeholder="Optional" /></label>
          <label>Equipment<input maxLength={500} value={form.equipment} onChange={(e) => set('equipment', e.target.value)} placeholder="Optional, for example: scaffold, lift" /></label>
          <label style={{ gridColumn: '1 / -1' }}>Notes<textarea rows={2} maxLength={1000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
          {crew.id && (
            <label style={{ display: 'flex', alignItems: 'center', gap: 6 }}>
              <input type="checkbox" checked={form.active} onChange={(e) => set('active', e.target.checked)} /> Active
            </label>
          )}
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
          {crew.id && <button type="button" className="ghost danger" onClick={remove} disabled={busy}>Delete</button>}
        </div>
      </form>
    </Modal>
  );
}

function BookCrew({ crew, jobs, onClose, onSaved }: { crew: any; jobs: any[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({ job_id: jobs[0]?.id || '', date: new Date().toISOString().slice(0, 10), time: '09:00', minutes: '' });
  const [warnings, setWarnings] = useState<any[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: string) => { setForm((current) => ({ ...current, [key]: value })); setWarnings([]); };
  const job = jobs.find((j) => j.id === form.job_id);

  const save = (force: boolean) => run(async () => {
    try {
      const res = await rpc('field', 'schedule_job_crew', {
        p_job: form.job_id, p_crew: crew.id, p_date: form.date, p_time: form.time,
        p_minutes: form.minutes ? Number(form.minutes) : null, p_force: force
      });
      if (!res.saved) {
        setWarnings(res.warnings || []);
        return;
      }
      toast.success('Booked', { detail: `${job?.label || 'Job'} for ${crew.name}` });
      await onSaved();
      onClose();
    } catch (err: any) {
      setError(err.message);
    }
  });
  const submit = (event: FormEvent) => { event.preventDefault(); return save(false); };

  return (
    <Modal title={`Book a job to ${crew.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        {jobs.length === 0 ? <p className="muted">No new or scheduled jobs to book.</p> : (
          <div className="form-grid">
            <label style={{ gridColumn: '1 / -1' }}>Job
              <select required value={form.job_id} onChange={(e) => set('job_id', e.target.value)}>
                {jobs.map((j) => <option key={j.id} value={j.id}>{j.label} {j.title}{j.crew_id === crew.id ? ' (this crew)' : ''}</option>)}
              </select>
            </label>
            <label>Day<input required type="date" value={form.date} onChange={(e) => set('date', e.target.value)} /></label>
            <label>Start<input required type="time" value={form.time} onChange={(e) => set('time', e.target.value)} /></label>
            <label>Minutes<input type="number" min={15} max={1440} value={form.minutes} onChange={(e) => set('minutes', e.target.value)}
              placeholder={job?.estimated_minutes ? String(job.estimated_minutes) : '60'} /></label>
          </div>
        )}
        <p className="muted">Everyone in the crew is checked for other jobs, leave and working hours. {crew.members.map((m: any) => m.name).join(', ')}.</p>
        {warnings.length > 0 && (
          <div role="alert" className="card" style={{ display: 'grid', gap: 4 }}>
            <strong>Check before booking</strong>
            {warnings.map((w, i) => <div key={i} style={{ fontSize: 'var(--text-sm)' }}>{w.message}</div>)}
          </div>
        )}
        <ErrorNotice message={error} />
        <div className="form-actions">
          {warnings.length > 0
            ? <button type="button" className="primary" disabled={busy} onClick={() => save(true)}>Book anyway</button>
            : <button className="primary" disabled={busy || !form.job_id} aria-busy={busy}>{busy ? 'Booking…' : 'Book'}</button>}
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
