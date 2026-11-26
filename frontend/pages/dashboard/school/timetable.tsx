import { useEffect, useState } from 'react';
import Segmented from '@/components/ui/Segmented';
import st from '@/styles/school.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { AutoTimetable } from '@/components/SchoolExtra';
import SchoolNav, { className } from '@/components/SchoolNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// The weekly timetable: periods down the side, days across. View it by class, teacher or room.
// The database refuses a teacher or a room in two places in the same period, and says who already has it.
export default function Timetable() {
  return <AppShell><TimetableApp /></AppShell>;
}

type Named = { id: string; name: string };
type Setup = {
  can_admin: boolean;
  classes: (Named & { section: string | null })[];
  subjects: Named[];
  teachers: (Named & { email: string | null; max_periods_week: number | null; periods: number })[];
  rooms: (Named & { capacity: number | null })[];
  periods: (Named & { starts_at: string; ends_at: string; is_break: boolean })[];
};
type Slot = { id: string; class_id: string; weekday: number; period_id: string; subject_id: string | null; teacher_id: string | null; room_id: string | null;
  class: string; subject: string | null; teacher: string | null; room: string | null };

const DAYS = [{ n: 1, name: 'Monday' }, { n: 2, name: 'Tuesday' }, { n: 3, name: 'Wednesday' }, { n: 4, name: 'Thursday' }, { n: 5, name: 'Friday' }, { n: 6, name: 'Saturday' }, { n: 7, name: 'Sunday' }];

function TimetableApp() {
  const [setup, setSetup] = useState<Setup | null>(null);
  const [view, setView] = useState<{ by: 'class' | 'teacher' | 'room'; id: string }>({ by: 'class', id: '' });
  const [slots, setSlots] = useState<Slot[] | null>(null);
  const [days, setDays] = useState(5);
  const [editing, setEditing] = useState<{ weekday: number; period_id: string; subject_id: string; teacher_id: string; room_id: string } | null>(null);
  const [adding, setAdding] = useState<null | 'period' | 'teacher' | 'room'>(null);
  const [form, setForm] = useState<Record<string, string>>({});
  const [overloads, setOverloads] = useState<{ teacher: string; periods: number; max: number }[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const loadSetup = () => rpc<Setup>('learning', 'school_tt_setup').then((s) => {
    setSetup(s);
    setView((v) => v.id ? v : { by: 'class', id: s.classes[0]?.id || '' });
  }).catch((err) => setError(err.message));
  const loadGrid = () => {
    if (!view.id) { setSlots([]); return; }
    rpc<Slot[]>('learning', 'school_tt_grid', { p_class: view.by === 'class' ? view.id : null, p_teacher: view.by === 'teacher' ? view.id : null, p_room: view.by === 'room' ? view.id : null })
      .then(setSlots).catch((err) => setError(err.message));
    rpc<any[]>('learning', 'school_tt_clashes').then(setOverloads).catch(() => setOverloads([]));
  };
  useEffect(() => { loadSetup(); }, []);
  useEffect(() => { loadGrid(); }, [view.by, view.id]);

  const slotAt = (weekday: number, period: string) => (slots || []).filter((s) => s.weekday === weekday && s.period_id === period);

  const saveSlot = () => run(async () => {
    if (!editing) return;
    try {
      const r = await rpc<{ warning?: string | null }>('learning', 'school_tt_set', { p_data: { class_id: view.id, ...editing } });
      if (r.warning) toast.info('Saved, with a warning', { detail: r.warning }); else toast.success('Timetable saved');
      setEditing(null);
      loadGrid(); loadSetup();
    } catch (err: any) { toast.error('That lesson clashes', { detail: err.message.replace(/^Clash: /, '') }); }
  });

  const saveThing = () => run(async () => {
    if (!adding) return;
    try {
      await rpc('learning', 'school_tt_save', { p_kind: adding, p_data: form });
      toast.success(adding === 'period' ? 'Period added' : adding === 'teacher' ? 'Teacher added' : 'Room added');
      setAdding(null); setForm({});
      loadSetup();
    } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });

  const options = view.by === 'class' ? (setup?.classes || []).map((c) => ({ id: c.id, name: className(c) })) : view.by === 'teacher' ? setup?.teachers || [] : setup?.rooms || [];
  const canEdit = view.by === 'class' && !!view.id;

  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head">
        <div>
          <h1>Timetable</h1>
          <p className="muted">Set each class’s week. A teacher or room can only be in one place at a time, so clashes are stopped before they happen.</p>
        </div>
        {setup?.can_admin && (
          <div className="row-actions">
            <button onClick={() => { setAdding('period'); setForm({}); }}>Add a period</button>
            <button onClick={() => { setAdding('teacher'); setForm({}); }}>Add a teacher</button>
            <button onClick={() => { setAdding('room'); setForm({}); }}>Add a room</button>
          </div>
        )}
      </div>
      {error && <ErrorNotice message={error} onRetry={() => window.location.reload()} />}
      {!setup ? (error ? null : <SkeletonTable rows={6} columns={6} />) : setup.periods.length === 0 || setup.classes.length === 0 ? (
        <div className="card"><EmptyState icon="scheduler" title="Add periods and classes first" line="Add the school day’s periods (for example 08:00 to 08:45), your teachers and rooms. Classes are added on the Classes page."
          action={setup.can_admin ? { label: 'Add a period', onClick: () => { setAdding('period'); setForm({}); } } : { label: 'Go to classes', href: '/dashboard/school' }} /></div>
      ) : (
        <div className="card stack">
          <div className="form-grid">
            <div className={st.filterField}>
              <span className="stat-label">Show by</span>
              <Segmented label="Show timetable by" value={view.by} onChange={(by: 'class' | 'teacher' | 'room') => { const first = by === 'class' ? setup.classes[0]?.id : by === 'teacher' ? setup.teachers[0]?.id : setup.rooms[0]?.id; setView({ by, id: first || '' }); }}
                options={[{ value: 'class', label: 'Class' }, { value: 'teacher', label: 'Teacher' }, { value: 'room', label: 'Room' }]} />
            </div>
            <label>{view.by === 'class' ? 'Class' : view.by === 'teacher' ? 'Teacher' : 'Room'}
              <select value={view.id} onChange={(e) => setView({ ...view, id: e.target.value })}>
                {options.length === 0 && <option value="">None yet</option>}
                {options.map((o) => <option key={o.id} value={o.id}>{o.name}</option>)}
              </select>
            </label>
            <label>Days<select value={days} onChange={(e) => setDays(Number(e.target.value))}><option value={5}>Monday to Friday</option><option value={6}>Monday to Saturday</option><option value={7}>Every day</option></select></label>
          </div>
          {overloads.length > 0 && <p className="notice" role="status"><strong>Needs attention:</strong> over their weekly limit: {overloads.map((o) => `${o.teacher} (${o.periods} of ${o.max})`).join(', ')}</p>}
          {!slots ? <SkeletonTable rows={6} columns={6} /> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Period</th>{DAYS.slice(0, days).map((d) => <th key={d.n}>{d.name}</th>)}</tr></thead>
                <tbody>
                  {setup.periods.map((p) => (
                    <tr key={p.id}>
                      <td><strong>{p.name}</strong><div className="muted small">{p.starts_at} to {p.ends_at}</div></td>
                      {DAYS.slice(0, days).map((d) => {
                        if (p.is_break) return <td key={d.n} className="muted">Break</td>;
                        const here = slotAt(d.n, p.id);
                        return (
                          <td key={d.n} className="wrap">
                            {here.map((s) => (
                              <div key={s.id}>
                                <strong>{s.subject || 'Lesson'}</strong>
                                <div className="muted small">{[view.by !== 'class' && s.class, view.by !== 'teacher' && s.teacher, view.by !== 'room' && s.room].filter(Boolean).join(' · ')}</div>
                              </div>
                            ))}
                            {canEdit && (
                              <button className="ghost small" onClick={() => setEditing({ weekday: d.n, period_id: p.id, subject_id: here[0]?.subject_id || '', teacher_id: here[0]?.teacher_id || '', room_id: here[0]?.room_id || '' })}>
                                {here.length ? 'Change' : 'Add'}
                              </button>
                            )}
                          </td>
                        );
                      })}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          {view.by !== 'class' && <p className="muted small">Switch to a class to change lessons.</p>}
        </div>
      )}

      {editing && setup && (
        <Modal title={`${DAYS[editing.weekday - 1].name}, ${setup.periods.find((p) => p.id === editing.period_id)?.name}`} onClose={() => setEditing(null)}>
          <form className="stack" onSubmit={(e) => { e.preventDefault(); saveSlot(); }}>
            <div className="form-grid">
              <label>Subject<select value={editing.subject_id} onChange={(e) => setEditing({ ...editing, subject_id: e.target.value })}><option value="">None</option>{setup.subjects.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
              <label>Teacher<select value={editing.teacher_id} onChange={(e) => setEditing({ ...editing, teacher_id: e.target.value })}><option value="">None</option>{setup.teachers.filter((t) => t.id === editing.teacher_id || (t as any).is_active !== false).map((t) => <option key={t.id} value={t.id}>{t.name}{t.max_periods_week ? ` (${t.periods} of ${t.max_periods_week} a week)` : ''}</option>)}</select></label>
              <label>Room<select value={editing.room_id} onChange={(e) => setEditing({ ...editing, room_id: e.target.value })}><option value="">None</option>{setup.rooms.map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}</select></label>
            </div>
            <p className="muted small">Leave all three empty to clear this slot.</p>
            <div className="actions"><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button><button type="button" className="ghost" onClick={() => setEditing(null)}>Cancel</button></div>
          </form>
        </Modal>
      )}

      {setup && <AutoTimetable setup={setup as any} days={days} onBuilt={() => { loadSetup(); loadGrid(); }} />}

      {adding && (
        <Modal title={adding === 'period' ? 'Add a period' : adding === 'teacher' ? 'Add a teacher' : 'Add a room'} onClose={() => setAdding(null)}>
          <form className="stack" onSubmit={(e) => { e.preventDefault(); saveThing(); }}>
            <div className="form-grid">
              <label>Name<input required value={form.name || ''} onChange={(e) => setForm({ ...form, name: e.target.value })} placeholder={adding === 'period' ? 'Period 1' : adding === 'teacher' ? 'Ms Khan' : 'Room 12'} /></label>
              {adding === 'period' && <>
                <label>Starts<input type="time" required value={form.starts_at || ''} onChange={(e) => setForm({ ...form, starts_at: e.target.value })} /></label>
                <label>Ends<input type="time" required value={form.ends_at || ''} onChange={(e) => setForm({ ...form, ends_at: e.target.value })} /></label>
                <label className="checkbox"><input type="checkbox" checked={form.is_break === 'true'} onChange={(e) => setForm({ ...form, is_break: String(e.target.checked) })} />This is a break</label>
              </>}
              {adding === 'teacher' && <>
                <label>Email<input type="email" value={form.email || ''} onChange={(e) => setForm({ ...form, email: e.target.value })} /></label>
                <label>Most periods a week<input type="number" min="1" value={form.max_periods_week || ''} onChange={(e) => setForm({ ...form, max_periods_week: e.target.value })} placeholder="No limit" /></label>
              </>}
              {adding === 'room' && <label>Seats<input type="number" min="1" value={form.capacity || ''} onChange={(e) => setForm({ ...form, capacity: e.target.value })} /></label>}
            </div>
            <div className="actions"><button className="primary" disabled={busy}>Save</button><button type="button" className="ghost" onClick={() => setAdding(null)}>Cancel</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}
