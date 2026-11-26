import { useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import Segmented from '@/components/ui/Segmented';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell from '@/components/AppShell';
import SchoolNav from '@/components/SchoolNav';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Exam seating: seat the classes sitting an exam across rooms (mixing classes so neighbours differ), print the room lists and admit cards.
export default function Seating() {
  return <AppShell><SeatingApp /></AppShell>;
}

type Seat = { contact_id: string; student: string; class: string | null; roll_no: string | null; room: string; room_id: string; seat_no: number };
type Plan = { school: string; exam: { id: string; name: string; held_on: string | null }; term: string | null; subjects: string[]; seats: Seat[] };

function SeatingApp() {
  const [setup, setSetup] = useState<any>(null);
  const [exams, setExams] = useState<any[]>([]);
  const [exam, setExam] = useState('');
  const [classes, setClasses] = useState<string[]>([]);
  const [rooms, setRooms] = useState<string[]>([]);
  const [plan, setPlan] = useState<Plan | null>(null);
  const [view, setView] = useState<'rooms' | 'cards'>('rooms');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    rpc('learning', 'school_tt_setup').then(setSetup).catch((e) => setError(e.message));
    rpc<any>('learning', 'school_exam_setup').then((d) => setExams(d.exams || [])).catch(() => setExams([]));
  }, []);
  useEffect(() => { if (exam) rpc<Plan>('learning', 'school_seating', { p_exam: exam }).then(setPlan).catch((e) => setError(e.message)); else setPlan(null); }, [exam]);
  const toggle = (list: string[], set: (v: string[]) => void, id: string) => set(list.includes(id) ? list.filter((x) => x !== id) : [...list, id]);
  const build = () => run(async () => {
    if (plan?.seats.length && !(await confirmDialog('Replace the current seating plan for this exam?'))) return;
    try {
      const r = await rpc<{ seated: number; seats: number }>('learning', 'school_seating_build', { p_exam: exam, p_classes: classes, p_rooms: rooms, p_confirm: true });
      toast.success(`${r.seated} students seated (${r.seats} seats)`);
      setPlan(await rpc<Plan>('learning', 'school_seating', { p_exam: exam }));
    } catch (err: any) { toast.error('Could not make the plan', { detail: err.message }); }
  });
  const byRoom = (plan?.seats || []).reduce<Record<string, Seat[]>>((acc, s) => { (acc[s.room] = acc[s.room] || []).push(s); return acc; }, {});

  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head no-print">
        <div><h1>Exam seating and admit cards</h1><p className="muted">Choose the exam, the classes sitting it and the rooms. Seats are filled room by room, alternating classes so that neighbours are from different classes.</p></div>
        {plan && plan.seats.length > 0 && <button onClick={() => window.print()}>Print</button>}
      </div>
      {error && <ErrorNotice message={error} onRetry={() => window.location.reload()} />}
      <section className="card stack no-print">
        <label>Exam<select value={exam} onChange={(e) => setExam(e.target.value)}><option value="">Choose an exam</option>{exams.map((x: any) => <option key={x.id} value={x.id}>{x.term ? `${x.term}: ` : ''}{x.name}</option>)}</select></label>
        {exam && setup?.can_admin && (
          <>
            <fieldset><legend>Classes sitting it</legend>{setup.classes.map((c: any) => <label key={c.id} className="checkbox"><input type="checkbox" checked={classes.includes(c.id)} onChange={() => toggle(classes, setClasses, c.id)} />{c.section ? `${c.name} ${c.section}` : c.name}</label>)}</fieldset>
            <fieldset><legend>Rooms</legend>{setup.rooms.map((r: any) => <label key={r.id} className="checkbox"><input type="checkbox" checked={rooms.includes(r.id)} onChange={() => toggle(rooms, setRooms, r.id)} />{r.name} ({r.capacity ? `${r.capacity} seats` : 'seats not set'})</label>)}</fieldset>
            <div className="actions"><button className="primary" disabled={busy || !classes.length || !rooms.length} onClick={build}>Make the seating plan</button></div>
          </>
        )}
      </section>
      {plan && plan.seats.length > 0 && (
        <>
          <div className="no-print">
            <Segmented label="Show seating as" value={view} onChange={setView} options={[
              { value: 'rooms', label: `Room lists ${Object.keys(byRoom).length}` },
              { value: 'cards', label: `Admit cards ${plan.seats.length}` }
            ]} />
          </div>
          {view === 'rooms' && Object.entries(byRoom).map(([room, seats]) => (
            <section key={room} className="card stack" style={{ breakAfter: 'page' }}>
              <h2>{room}: {plan.exam.name}{plan.exam.held_on ? `, ${formatDate(plan.exam.held_on)}` : ''}</h2>
              <div className="table-wrap"><table>
                <thead><tr><th>Seat</th><th>Student</th><th>Class</th><th>Roll</th><th>Signature</th></tr></thead>
                <tbody>{seats.map((s) => <tr key={s.contact_id}><td>{s.seat_no}</td><td>{s.student}</td><td>{s.class}</td><td>{s.roll_no || ''}</td><td style={{ minWidth: 120 }} /></tr>)}</tbody>
              </table></div>
            </section>
          ))}
          {view === 'cards' && (
            <div className="form-grid">
              {plan.seats.map((s) => (
                <article key={s.contact_id} className="card stack" style={{ breakInside: 'avoid' }}>
                  <p className="muted small">{plan.school}</p>
                  <h3>Admit card</h3>
                  <p><strong>{s.student}</strong><br />{s.class}{s.roll_no ? `, roll ${s.roll_no}` : ''}</p>
                  <p>{plan.term ? `${plan.term}, ` : ''}{plan.exam.name}{plan.exam.held_on ? ` on ${formatDate(plan.exam.held_on)}` : ''}</p>
                  <p><strong>{s.room}, seat {s.seat_no}</strong></p>
                  <p className="muted small">Bring this card to every paper. Signature of the principal: ____________</p>
                </article>
              ))}
            </div>
          )}
        </>
      )}
      {plan && plan.seats.length === 0 && (
        <div className="card"><EmptyState compact icon="docs" title="No seating plan yet" line={setup?.can_admin ? 'Tick the classes sitting this exam and the rooms to use, then make the plan.' : 'An owner or admin makes the plan for this exam.'} /></div>
      )}
      {!exam && <p className="muted no-print">Choose an exam to see or make its seating plan.</p>}
    </div>
  );
}
