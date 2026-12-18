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

export default function FieldShifts() {
  return <AppShell><ShiftsApp /></AppShell>;
}

const DAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

// Weekly working hours per technician, time off and who is on call.
// Suggestions and "Plan my day" skip anyone off shift or away.
function ShiftsApp() {
  const manager = !!useAccount()?.isManager;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [hoursFor, setHoursFor] = useState<any | null>(null);
  const [offEditing, setOffEditing] = useState<any | null>(null);
  const [callEditing, setCallEditing] = useState<any | null>(null);

  const load = async () => {
    try {
      setData(await rpc('field', 'list_shifts'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const techs: any[] = data?.technicians || [];
  const dayCell = (t: any, day: number) => {
    if (t.hours.length) {
      const h = t.hours.find((x: any) => x.weekday === day);
      return h ? `${h.starts}–${h.ends}` : <span className="muted">Off</span>;
    }
    return (t.work_days || []).includes(day) ? <span className="muted">{t.work_start}–{t.work_end}</span> : <span className="muted">Off</span>;
  };

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Shifts</h1>
          <p className="muted">When each technician works, their time off and who is on call. Nobody is suggested or planned outside their hours.</p>
        </div>
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {!data ? (error ? null : <SkeletonTable rows={3} columns={8} />) : techs.length === 0 ? (
        <div className="card"><EmptyState icon="users" title="No technicians yet" line="Add your technicians in Field settings, then set their hours here." /></div>
      ) : (
        <>
          <section className="card table-wrap" aria-labelledby="hours-head">
            <h2 id="hours-head" style={{ margin: '0 0 8px', fontSize: 'var(--text-lg)' }}>Weekly hours</h2>
            <table>
              <thead><tr><th>Technician</th>{DAYS.map((d) => <th key={d}>{d}</th>)}<th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {techs.map((t) => (
                  <tr key={t.id}>
                    <td>
                      <strong>{t.name}</strong>
                      {t.today && <div><span className="badge waiting">{t.today}</span></div>}
                      {!t.hours.length && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>Default hours</div>}
                    </td>
                    {DAYS.map((_, i) => <td key={i}>{dayCell(t, i + 1)}</td>)}
                    <td className={s.rowActions}>{manager && <button className="small ghost" onClick={() => setHoursFor(t)} aria-label={`Set hours for ${t.name}`}>Set hours</button>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </section>

          <section className="card" aria-labelledby="off-head" style={{ display: 'grid', gap: 10 }}>
            <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
              <h2 id="off-head" style={{ margin: 0, fontSize: 'var(--text-lg)' }}>Time off</h2>
              {manager && <button className="small" onClick={() => setOffEditing({})}><Icon name="plus" size={14} /> Add time off</button>}
            </div>
            {data.time_off.length === 0 ? <p className="muted" style={{ margin: 0 }}>Nobody is off. Approved leave from HR shows here too.</p> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Technician</th><th>From</th><th>To</th><th>Reason</th><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>
                    {data.time_off.map((o: any) => (
                      <tr key={`${o.source}-${o.id}`}>
                        <td>{o.technician}</td>
                        <td>{formatDate(o.starts_on)}</td>
                        <td>{formatDate(o.ends_on)}</td>
                        <td>{o.reason || <span className="muted">—</span>}</td>
                        <td className={s.rowActions}>{manager && o.source === 'field'
                          ? <button className="small ghost" onClick={() => setOffEditing(o)}>Edit</button>
                          : o.source === 'hr' && <span className="muted" style={{ fontSize: 'var(--text-xs)' }}>Change in HR</span>}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>

          <section className="card" aria-labelledby="call-head" style={{ display: 'grid', gap: 10 }}>
            <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
              <h2 id="call-head" style={{ margin: 0, fontSize: 'var(--text-lg)' }}>On call</h2>
              {manager && <button className="small" onClick={() => setCallEditing({})}><Icon name="plus" size={14} /> Add on-call turn</button>}
            </div>
            {data.on_call.length === 0 ? <p className="muted" style={{ margin: 0 }}>No on-call turns planned.</p> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Technician</th><th>From</th><th>To</th><th>Note</th><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>
                    {data.on_call.map((c: any) => (
                      <tr key={c.id}>
                        <td>{c.technician} {c.now && <span className="badge active">On call now</span>}</td>
                        <td>{c.starts_at.replace('T', ' ')}</td>
                        <td>{c.ends_at.replace('T', ' ')}</td>
                        <td>{c.note || <span className="muted">—</span>}</td>
                        <td className={s.rowActions}>{manager && <button className="small ghost" onClick={() => setCallEditing(c)}>Edit</button>}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>
        </>
      )}

      {hoursFor && <HoursForm tech={hoursFor} onClose={() => setHoursFor(null)} onSaved={load} />}
      {offEditing && <TimeOffForm item={offEditing} technicians={techs} onClose={() => setOffEditing(null)} onSaved={load} />}
      {callEditing && <OnCallForm item={callEditing} technicians={techs} onClose={() => setCallEditing(null)} onSaved={load} />}
    </div>
  );
}

type DayRow = { on: boolean; starts: string; ends: string };

function HoursForm({ tech, onClose, onSaved }: { tech: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const [rows, setRows] = useState<DayRow[]>(() => DAYS.map((_, i) => {
    const day = i + 1;
    const h = tech.hours.find((x: any) => x.weekday === day);
    if (h) return { on: true, starts: h.starts, ends: h.ends };
    const on = !tech.hours.length && (tech.work_days || []).includes(day);
    return { on, starts: tech.work_start || '08:00', ends: tech.work_end || '17:00' };
  }));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const update = (i: number, patch: Partial<DayRow>) => setRows((current) => current.map((r, k) => (k === i ? { ...r, ...patch } : r)));

  const save = (hours: any[], message: string) => run(async () => {
    try {
      await rpc('field', 'save_tech_hours', { p_tech: tech.id, p_hours: hours });
      toast.success(message, { detail: tech.name });
      await onSaved();
      onClose();
    } catch (err: any) {
      setError(err.message);
    }
  });
  const submit = (event: FormEvent) => {
    event.preventDefault();
    const hours = rows.map((r, i) => ({ weekday: i + 1, ...r })).filter((r) => r.on).map(({ weekday, starts, ends }) => ({ weekday, starts, ends }));
    if (!hours.length) { setError('Tick at least one working day'); return; }
    return save(hours, 'Hours saved');
  };

  return (
    <Modal title={`Hours for ${tech.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div style={{ display: 'grid', gap: 6 }}>
          {rows.map((r, i) => (
            <div key={i} style={{ display: 'grid', gridTemplateColumns: '90px 1fr 1fr', gap: 8, alignItems: 'center' }}>
              <label style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
                <input type="checkbox" checked={r.on} onChange={(e) => update(i, { on: e.target.checked })} /> {DAYS[i]}
              </label>
              <input type="time" aria-label={`${DAYS[i]} start`} disabled={!r.on} value={r.starts} onChange={(e) => update(i, { starts: e.target.value })} />
              <input type="time" aria-label={`${DAYS[i]} finish`} disabled={!r.on} value={r.ends} onChange={(e) => update(i, { ends: e.target.value })} />
            </div>
          ))}
        </div>
        <p className="muted">Unticked days are days off. Jobs already booked are not moved.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
          {tech.hours.length > 0 && <button type="button" className="ghost" disabled={busy} onClick={() => save([], 'Back to default hours')}>Use default hours</button>}
        </div>
      </form>
    </Modal>
  );
}

function TimeOffForm({ item, technicians, onClose, onSaved }: { item: any; technicians: any[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({
    technician_id: item.technician_id || technicians[0]?.id || '', starts_on: item.starts_on || '', ends_on: item.ends_on || '', reason: item.reason || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const res = await rpc('field', 'save_time_off', { p_id: item.id || null, p_data: form });
        toast.success('Time off saved', res?.booked_jobs ? { detail: `${res.booked_jobs} booked job${res.booked_jobs === 1 ? '' : 's'} in that time need someone else` } : undefined);
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const remove = () => run(async () => {
    if (!window.confirm('Delete this time off?')) return;
    try {
      await rpc('field', 'delete_time_off', { p_id: item.id });
      toast.success('Time off deleted');
      await onSaved();
      onClose();
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <Modal title={item.id ? 'Edit time off' : 'Add time off'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Technician
            <select required value={form.technician_id} onChange={(e) => set('technician_id', e.target.value)}>
              {technicians.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
            </select>
          </label>
          <label>Reason<input maxLength={200} value={form.reason} onChange={(e) => set('reason', e.target.value)} placeholder="For example: Training" /></label>
          <label>First day<input type="date" required value={form.starts_on} onChange={(e) => set('starts_on', e.target.value)} /></label>
          <label>Last day<input type="date" min={form.starts_on || undefined} value={form.ends_on} onChange={(e) => set('ends_on', e.target.value)} /></label>
        </div>
        <p className="muted">Holidays and leave go in HR; they are picked up here on their own.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
          {item.id && <button type="button" className="ghost danger" onClick={remove} disabled={busy}>Delete</button>}
        </div>
      </form>
    </Modal>
  );
}

function OnCallForm({ item, technicians, onClose, onSaved }: { item: any; technicians: any[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({
    technician_id: item.technician_id || technicians[0]?.id || '', starts_at: item.starts_at || '', ends_at: item.ends_at || '', note: item.note || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('field', 'save_on_call', { p_id: item.id || null, p_data: form });
        toast.success('On-call turn saved');
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const remove = () => run(async () => {
    if (!window.confirm('Delete this on-call turn?')) return;
    try {
      await rpc('field', 'delete_on_call', { p_id: item.id });
      toast.success('On-call turn deleted');
      await onSaved();
      onClose();
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <Modal title={item.id ? 'Edit on-call turn' : 'Add on-call turn'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Technician
            <select required value={form.technician_id} onChange={(e) => set('technician_id', e.target.value)}>
              {technicians.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
            </select>
          </label>
          <label>Note<input maxLength={200} value={form.note} onChange={(e) => set('note', e.target.value)} placeholder="For example: Nights and weekend" /></label>
          <label>From<input type="datetime-local" required value={form.starts_at} onChange={(e) => set('starts_at', e.target.value)} /></label>
          <label>To<input type="datetime-local" required min={form.starts_at || undefined} value={form.ends_at} onChange={(e) => set('ends_at', e.target.value)} /></label>
        </div>
        <p className="muted">Times are in the company&apos;s time zone. A turn can be up to 31 days.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
          {item.id && <button type="button" className="ghost danger" onClick={remove} disabled={busy}>Delete</button>}
        </div>
      </form>
    </Modal>
  );
}
