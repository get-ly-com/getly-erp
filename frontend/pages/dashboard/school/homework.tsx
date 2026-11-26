import { useEffect, useState } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/router';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import SchoolNav, { className as classLabel, type Overview } from '@/components/SchoolNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Homework and gradebook for one class: set assignments with a weight, record who handed in,
// mark them, and see each student's weighted grade per subject and overall.
export default function Homework() {
  return <AppShell><HomeworkApp /></AppShell>;
}

const CATEGORIES: Record<string, string> = { homework: 'Homework', classwork: 'Classwork', project: 'Project', quiz: 'Quiz', test: 'Test' };
const HANDIN: Record<string, string> = { missing: 'Missing', submitted: 'Handed in', late: 'Late', excused: 'Excused', marked: 'Marked' };
const HANDIN_BADGE: Record<string, string> = { missing: 'rejected', submitted: 'sent', late: 'partial', excused: 'pending', marked: 'paid' };
const today = () => new Date().toISOString().slice(0, 10);

type Work = { contact_id: string; status: string; submitted_on: string | null; marks: number | null; feedback: string | null };
type Assignment = { id: string; title: string; details: string | null; category: string; subject_id: string | null; subject: string | null; set_on: string; due_on: string | null; max_marks: number; weight: number; submitted: number; marked: number; work: Work[] };
type Book = {
  class: { id: string; name: string; section: string | null; teacher: string | null };
  subjects: { id: string; name: string }[];
  students: { contact_id: string; name: string; roll_no: string | null }[];
  assignments: Assignment[];
  grades: { contact_id: string; subject_id: string | null; overall: boolean; percent: number; pieces: number; grade: string | null }[];
};
type Row = { contact_id: string; name: string; status: string; submitted_on: string; marks: string; feedback: string };

function HomeworkApp() {
  const router = useRouter();
  const classId = typeof router.query.class === 'string' ? router.query.class : '';
  const [classes, setClasses] = useState<Overview['classes'] | null>(null);
  const [book, setBook] = useState<Book | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<Record<string, any> | null>(null);
  const [marking, setMarking] = useState<{ a: Assignment; rows: Row[] } | null>(null);
  const [view, setView] = useState<'work' | 'grades'>('work');
  const { busy, run } = useSubmit();

  useEffect(() => { rpc<Overview>('learning', 'school_overview').then((o) => setClasses(o.classes.filter((c) => c.is_active))).catch((err) => setError(err.message)); }, []);
  useEffect(() => {
    if (!router.isReady || classId || !classes?.length) return;
    router.replace({ query: { class: classes[0].id } }, undefined, { shallow: true });
  }, [router.isReady, classId, classes]);
  const load = () => { if (!classId) return; rpc<Book>('learning', 'school_gradebook', { p_class: classId }).then((b) => { setBook(b); setError(''); }).catch((err) => setError(err.message)); };
  useEffect(() => { setBook(null); load(); }, [classId]);

  const save = (fn: string, params: Record<string, unknown>, done: string, after: () => void) => run(async () => {
    try { await rpc('learning', fn, params); toast.success(done); after(); load(); } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });

  const openMarking = (a: Assignment) => {
    const by = new Map(a.work.map((w) => [w.contact_id, w]));
    setMarking({ a, rows: (book?.students || []).map((s) => {
      const w = by.get(s.contact_id);
      return { contact_id: s.contact_id, name: s.name, status: w?.status || 'missing', submitted_on: w?.submitted_on || today(), marks: w?.marks == null ? '' : String(w.marks), feedback: w?.feedback || '' };
    }) });
  };

  const grade = (contact: string, subject: string | null) => book?.grades.find((g) => g.contact_id === contact && (subject ? g.subject_id === subject && !g.overall : g.overall));
  const usedSubjects = (book?.subjects || []).filter((s) => book?.assignments.some((a) => a.subject_id === s.id));

  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head">
        <div>
          <h1>Homework and grades</h1>
          <p className="muted">Set work for a class, record who handed it in, mark it, and keep a weighted gradebook.</p>
        </div>
        <div className="row-actions">
          {classes && classes.length > 0 && (
            <label className="inline">Class <select value={classId} onChange={(e) => router.replace({ query: { class: e.target.value } }, undefined, { shallow: true })}>
              {classes.map((c) => <option key={c.id} value={c.id}>{classLabel(c)}</option>)}
            </select></label>
          )}
          {book && <button className="primary" onClick={() => setForm({ class_id: classId, title: '', category: 'homework', subject_id: '', set_on: today(), due_on: '', max_marks: '10', weight: '1', details: '' })}>Set work</button>}
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {classes && classes.length === 0 && <div className="card"><EmptyState icon="docs" title="No classes yet" line="Add a class on the Classes page, then set its homework here." /></div>}
      {classId && !book && !error && <SkeletonTable rows={5} columns={5} />}
      {book && (
        <>
          <p className="muted small"><Link href={`/dashboard/school/class/${book.class.id}`}>{classLabel(book.class)}</Link>{book.class.teacher ? ` · ${book.class.teacher}` : ''} · {book.students.length} students</p>
          <div className="tabs" role="tablist" aria-label="Homework view">
            <button type="button" role="tab" aria-selected={view === 'work'} className={view === 'work' ? 'active' : ''} onClick={() => setView('work')}>Assignments</button>
            <button type="button" role="tab" aria-selected={view === 'grades'} className={view === 'grades' ? 'active' : ''} onClick={() => setView('grades')}>Gradebook</button>
          </div>

          {view === 'work' && (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Assignment</th><th>Subject</th><th>Due</th><th className="num">Out of</th><th className="num">Weight</th><th className="num">Handed in</th><th className="num">Marked</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {book.assignments.length === 0 && <tr><td colSpan={8}><EmptyState compact icon="docs" title="No work set yet" line="Set homework, a project or a test; give tests a bigger weight so they count for more." /></td></tr>}
                  {book.assignments.map((a) => (
                    <tr key={a.id}>
                      <td><strong>{a.title}</strong><div className="muted small">{CATEGORIES[a.category]} · set {a.set_on}</div></td>
                      <td>{a.subject || '—'}</td>
                      <td>{a.due_on || '—'}</td>
                      <td className="num">{a.max_marks}</td>
                      <td className="num">{a.weight}</td>
                      <td className="num">{a.submitted} of {book.students.length}</td>
                      <td className="num">{a.marked}</td>
                      <td><div className="row-actions">
                        <button onClick={() => openMarking(a)}>Hand-ins and marks</button>
                        <button className="ghost" onClick={() => setForm({ ...a, class_id: classId, subject_id: a.subject_id || '', due_on: a.due_on || '', details: a.details || '', max_marks: String(a.max_marks), weight: String(a.weight) })}>Edit</button>
                      </div></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}

          {view === 'grades' && (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Student</th>{usedSubjects.map((s) => <th key={s.id} className="num">{s.name}</th>)}<th className="num">Overall</th></tr></thead>
                <tbody>
                  {book.students.length === 0 && <tr><td colSpan={usedSubjects.length + 2}><EmptyState compact icon="contact" title="No students in this class" line="Enrol students on the class page." /></td></tr>}
                  {book.students.map((s) => {
                    const o = grade(s.contact_id, null);
                    return (
                      <tr key={s.contact_id}>
                        <td><strong>{s.name}</strong>{s.roll_no && <div className="muted small">{s.roll_no}</div>}</td>
                        {usedSubjects.map((sub) => { const g = grade(s.contact_id, sub.id); return <td key={sub.id} className="num">{g ? `${g.percent}%` : '—'}{g?.grade && <div className="muted small">{g.grade}</div>}</td>; })}
                        <td className="num"><strong>{o ? `${o.percent}%` : '—'}</strong>{o?.grade && <div className="muted small">{o.grade} · {o.pieces} marked</div>}</td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
              <p className="muted small">Weighted: each mark counts as marks ÷ out of × weight. Excused work is left out; missing work counts only once it is marked.</p>
            </div>
          )}
        </>
      )}

      {form && book && (
        <Modal title={form.id ? 'Edit assignment' : 'Set work'} onClose={() => setForm(null)}>
          <form onSubmit={(e) => { e.preventDefault(); save('school_assignment_save', { p_data: form }, 'Assignment saved', () => setForm(null)); }}>
            <div className="form-grid">
              <label className="span-2">Title<input required maxLength={200} value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} /></label>
              <label>Type<select value={form.category} onChange={(e) => setForm({ ...form, category: e.target.value })}>{Object.entries(CATEGORIES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
              <label>Subject<select value={form.subject_id} onChange={(e) => setForm({ ...form, subject_id: e.target.value })}><option value="">No subject</option>{book.subjects.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
              <label>Set on<input type="date" required value={form.set_on} onChange={(e) => setForm({ ...form, set_on: e.target.value })} /></label>
              <label>Due<input type="date" value={form.due_on} onChange={(e) => setForm({ ...form, due_on: e.target.value })} /></label>
              <label>Out of<input required inputMode="decimal" value={form.max_marks} onChange={(e) => setForm({ ...form, max_marks: e.target.value })} /></label>
              <label>Weight<input required inputMode="decimal" value={form.weight} onChange={(e) => setForm({ ...form, weight: e.target.value })} /></label>
              <label className="span-2">Instructions<textarea maxLength={4000} value={form.details} onChange={(e) => setForm({ ...form, details: e.target.value })} /></label>
            </div>
            <div className="modal-actions">
              {form.id && <button type="button" className="ghost" onClick={() => save('school_assignment_delete', { p_id: form.id }, 'Assignment deleted', () => setForm(null))}>Delete</button>}
              <button type="button" onClick={() => setForm(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button>
            </div>
          </form>
        </Modal>
      )}

      {marking && (
        <Modal title={`${marking.a.title}: hand-ins and marks`} onClose={() => setMarking(null)}>
          <form onSubmit={(e) => { e.preventDefault(); save('school_submissions_save', { p_assignment: marking.a.id, p_rows: marking.rows.map(({ name, ...r }) => r) }, 'Marks saved', () => setMarking(null)); }}>
            <p className="muted">Out of {marking.a.max_marks}, weight {marking.a.weight}.</p>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Student</th><th>Status</th><th>Handed in</th><th className="num">Marks</th><th>Feedback</th></tr></thead>
                <tbody>
                  {marking.rows.map((r, i) => {
                    const set = (patch: Partial<Row>) => setMarking({ ...marking, rows: marking.rows.map((x, j) => j === i ? { ...x, ...patch } : x) });
                    return (
                      <tr key={r.contact_id}>
                        <td>{r.name}<div><span className={`badge ${HANDIN_BADGE[r.status]}`}>{HANDIN[r.status]}</span></div></td>
                        <td><select aria-label={`Status for ${r.name}`} value={r.status} onChange={(e) => set({ status: e.target.value })}>{Object.entries(HANDIN).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></td>
                        <td><input type="date" aria-label={`Handed in date for ${r.name}`} value={r.submitted_on} disabled={['missing', 'excused'].includes(r.status)} onChange={(e) => set({ submitted_on: e.target.value })} /></td>
                        <td className="num"><input inputMode="decimal" aria-label={`Marks for ${r.name}`} size={4} value={r.marks} disabled={r.status === 'excused'} onChange={(e) => set({ marks: e.target.value })} /></td>
                        <td><input aria-label={`Feedback for ${r.name}`} maxLength={1000} value={r.feedback} onChange={(e) => set({ feedback: e.target.value })} /></td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
            <div className="modal-actions"><button type="button" onClick={() => setMarking(null)}>Cancel</button><button className="primary" disabled={busy}>Save marks</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}
