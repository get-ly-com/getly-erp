import Link from 'next/link';
import st from '@/styles/school.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import SchoolNav, { className, Overview } from '@/components/SchoolNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Exams inside a term (midterm, final…), each with a weight. Marks are entered per class, exam and subject,
// graded on the school's own scale, then rolled up into the term result and the printable report card.
export default function Exams() {
  return <AppShell><ExamsApp /></AppShell>;
}

type Band = { min_percent: number | string; grade: string; remark: string | null };
type Exam = { id: string; term_id: string; term: string; name: string; weight: number; max_marks: number; held_on: string | null; marks: number };
type Setup = { can_admin: boolean; bands: Band[]; exams: Exam[] };
type Row = { contact_id: string; name: string; roll_no: string | null; marks: number | null; absent: boolean; comment: string | null; grade: string | null };

function ExamsApp() {
  const [overview, setOverview] = useState<Overview | null>(null);
  const [setup, setSetup] = useState<Setup | null>(null);
  const [pick, setPick] = useState({ class: '', exam: '', subject: '' });
  const [sheet, setSheet] = useState<{ max_marks: number; rows: Row[] } | null>(null);
  const [edits, setEdits] = useState<Record<string, { marks: string; absent: boolean; comment: string }>>({});
  const [examForm, setExamForm] = useState<Record<string, string> | null>(null);
  const [scale, setScale] = useState<Band[] | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const loadSetup = () => rpc<Setup>('learning', 'school_exam_setup').then((s) => {
    setSetup(s);
    setPick((p) => ({ ...p, exam: p.exam || s.exams[0]?.id || '' }));
  }).catch((err) => setError(err.message));

  useEffect(() => {
    rpc<Overview>('learning', 'school_overview').then((o) => {
      setOverview(o);
      setPick((p) => ({ ...p, class: o.classes.find((c) => c.is_active)?.id || '', subject: o.subjects[0]?.id || '' }));
    }).catch((err) => setError(err.message));
    loadSetup();
  }, []);

  const loadSheet = () => {
    if (!pick.class || !pick.exam || !pick.subject) { setSheet(null); return; }
    setSheet(null);
    rpc<{ max_marks: number; rows: Row[] }>('learning', 'school_exam_sheet', { p_class: pick.class, p_exam: pick.exam, p_subject: pick.subject })
      .then((s) => { setSheet(s); setEdits({}); }).catch((err) => setError(err.message));
  };
  useEffect(() => { loadSheet(); }, [pick.class, pick.exam, pick.subject]);

  const exam = setup?.exams.find((e) => e.id === pick.exam);
  const value = (r: Row) => edits[r.contact_id] || { marks: r.marks === null ? '' : String(Number(r.marks)), absent: r.absent, comment: r.comment || '' };
  const edit = (r: Row, patch: Partial<{ marks: string; absent: boolean; comment: string }>) => setEdits({ ...edits, [r.contact_id]: { ...value(r), ...patch } });

  const saveMarks = () => run(async () => {
    try {
      const marks = Object.entries(edits).filter(([, v]) => v.absent || v.marks !== '')
        .map(([contact_id, v]) => ({ contact_id, marks: v.absent ? null : Number(v.marks), absent: v.absent, comment: v.comment }));
      const n = await rpc<number>('learning', 'school_save_exam_marks', { p_class: pick.class, p_exam: pick.exam, p_subject: pick.subject, p_marks: marks });
      toast.success('Marks saved', { detail: `${n} ${n === 1 ? 'student' : 'students'}. Grades use your school’s scale.` });
      loadSheet(); loadSetup();
    } catch (err: any) { toast.error('Could not save the marks', { detail: err.message }); }
  });

  const publish = () => run(async () => {
    if (!exam) return;
    try {
      const n = await rpc<number>('learning', 'school_exam_publish', { p_class: pick.class, p_term: exam.term_id });
      toast.success('Term results updated', { detail: `${n} subject results copied to ${exam.term}. Parents see them on their link and on the term report card.` });
    } catch (err: any) { toast.error('Could not update the term results', { detail: err.message }); }
  });

  const saveExam = () => run(async () => {
    if (!examForm) return;
    try {
      const id = await rpc<string>('learning', 'school_save_exam', { p_data: examForm });
      toast.success(examForm.id ? 'Exam saved' : 'Exam added');
      setExamForm(null);
      await loadSetup();
      setPick((p) => ({ ...p, exam: id }));
    } catch (err: any) { toast.error('Could not save the exam', { detail: err.message }); }
  });

  const saveScale = () => run(async () => {
    if (!scale) return;
    try {
      await rpc('learning', 'school_save_scale', { p_bands: scale.filter((b) => b.grade.trim()).map((b) => ({ ...b, min_percent: Number(b.min_percent) })) });
      toast.success('Grade scale saved', { detail: 'New grades apply everywhere marks are shown.' });
      setScale(null);
      loadSetup(); loadSheet();
    } catch (err: any) { toast.error('Could not save the scale', { detail: err.message }); }
  });

  const termExams = setup && exam ? setup.exams.filter((e) => e.term_id === exam.term_id) : [];
  const totalWeight = termExams.reduce((s, e) => s + Number(e.weight), 0);

  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head">
        <div>
          <h1>Exams</h1>
          <p className="muted">Each exam counts toward the term by its weight. Enter marks, then print each student’s exam report card or send the results to the term report.</p>
        </div>
        {setup?.can_admin && (
          <div className="row-actions">
            <button onClick={() => setScale(setup.bands.length ? setup.bands : [{ min_percent: 90, grade: 'A', remark: '' }, { min_percent: 80, grade: 'B', remark: '' }, { min_percent: 70, grade: 'C', remark: '' }, { min_percent: 60, grade: 'D', remark: '' }, { min_percent: 50, grade: 'E', remark: '' }, { min_percent: 0, grade: 'F', remark: '' }])}>Grade scale</button>
            <button className="primary" onClick={() => setExamForm({ term_id: overview?.terms[0]?.id || '', name: '', weight: '100', max_marks: '100' })}>Add an exam</button>
          </div>
        )}
      </div>
      {error && <ErrorNotice message={error} onRetry={() => window.location.reload()} />}
      {setup && (
        <p className="muted small">Grade scale: {setup.bands.length ? setup.bands.map((b) => `${b.grade} from ${Number(b.min_percent)}%`).join(', ') : 'the built-in A to F scale (A from 90%, B 80%, C 70%, D 60%, E 50%). Set your own with Grade scale.'}</p>
      )}
      {!overview || !setup ? (error ? null : <SkeletonTable rows={5} columns={4} />) : setup.exams.length === 0 || !overview.classes.length || !overview.subjects.length ? (
        <div className="card"><EmptyState icon="docs" title="Add an exam to start" line="You need at least one class, one subject and one term (on the Classes page), then add exams such as Midterm and Final."
          action={setup.can_admin && overview.terms.length ? { label: 'Add an exam', onClick: () => setExamForm({ term_id: overview.terms[0].id, name: '', weight: '100', max_marks: '100' }) } : { label: 'Go to classes', href: '/dashboard/school' }} /></div>
      ) : (
        <div className="card stack">
          <div className="form-grid">
            <label>Exam<select value={pick.exam} onChange={(e) => setPick({ ...pick, exam: e.target.value })}>{setup.exams.map((e) => <option key={e.id} value={e.id}>{e.term}: {e.name}</option>)}</select></label>
            <label>Class<select value={pick.class} onChange={(e) => setPick({ ...pick, class: e.target.value })}>{overview.classes.filter((c) => c.is_active).map((c) => <option key={c.id} value={c.id}>{className(c)}</option>)}</select></label>
            <label>Subject<select value={pick.subject} onChange={(e) => setPick({ ...pick, subject: e.target.value })}>{overview.subjects.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
          </div>
          {exam && (
            <p className="muted small">
              {exam.name}: out of {Number(exam.max_marks)}, weight {Number(exam.weight)} of {totalWeight} for {exam.term}{exam.held_on ? `, held ${formatDate(exam.held_on)}` : ''}.
              {setup.can_admin && <> <button className="ghost small" onClick={() => setExamForm({ id: exam.id, term_id: exam.term_id, name: exam.name, weight: String(exam.weight), max_marks: String(exam.max_marks), held_on: exam.held_on || '' })}>Edit exam</button></>}
            </p>
          )}
          {!sheet ? <SkeletonTable rows={5} columns={5} /> : sheet.rows.length === 0 ? <p className="muted">This class has no students yet.</p> : (
            <>
              <p className="muted small" role="status" aria-live="polite">
                {(() => { const left = sheet.rows.filter((r) => !value(r).absent && (value(r).marks === '' || value(r).marks === null || value(r).marks === undefined)).length; const unsaved = Object.keys(edits).length; return `${sheet.rows.length - left} of ${sheet.rows.length} marked${left ? ` · ${left} still to enter` : ''}${unsaved ? ` · ${unsaved} unsaved` : ''}`; })()}
              </p>
              <div className="table-wrap">
                <table>
                  <thead><tr><th className={st.wide}>Roll</th><th>Student</th><th>Marks</th><th>Absent</th><th>Grade</th><th className={st.wide}>Comment</th><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>
                    {sheet.rows.map((r) => (
                      <tr key={r.contact_id}>
                        <td className={st.wide}>{r.roll_no || '—'}</td>
                        <td><strong>{r.name}</strong></td>
                        <td><input aria-label={`Marks for ${r.name}`} type="number" min="0" max={Number(sheet.max_marks)} step="any" style={{ width: '6rem' }} disabled={value(r).absent}
                          aria-invalid={Number(value(r).marks) > Number(sheet.max_marks) || undefined}
                          value={value(r).marks} onChange={(e) => edit(r, { marks: e.target.value })} />
                          {Number(value(r).marks) > Number(sheet.max_marks) && <div className="late small">Above {Number(sheet.max_marks)}</div>}</td>
                        <td><input aria-label={`${r.name} was absent`} type="checkbox" checked={value(r).absent} onChange={(e) => edit(r, { absent: e.target.checked, marks: e.target.checked ? '' : value(r).marks })} /></td>
                        <td><strong>{r.grade || '—'}</strong></td>
                        <td className={st.wide}><input aria-label={`Comment for ${r.name}`} value={value(r).comment} onChange={(e) => edit(r, { comment: e.target.value })} /></td>
                        <td>{exam && <Link href={`/dashboard/school/exam-card/${r.contact_id}?term=${exam.term_id}`} aria-label={`Exam report for ${r.name}`}>Exam report</Link>}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
              <div className="actions">
                <button className="primary" disabled={busy || !Object.keys(edits).length} onClick={saveMarks}>{busy ? 'Saving…' : Object.keys(edits).length ? `Save ${Object.keys(edits).length} ${Object.keys(edits).length === 1 ? 'change' : 'changes'}` : 'Save marks'}</button>
                <button disabled={busy} onClick={publish}>Send this class’s results to the term report</button>
              </div>
              <p className="muted small">An absent student scores zero for that exam. An exam with no mark yet is left out of the term result until it is entered.</p>
            </>
          )}
        </div>
      )}

      {examForm && overview && (
        <Modal title={examForm.id ? 'Edit exam' : 'Add an exam'} onClose={() => setExamForm(null)}>
          <form className="stack" onSubmit={(e) => { e.preventDefault(); saveExam(); }}>
            <div className="form-grid">
              <label>Term<select required value={examForm.term_id} onChange={(e) => setExamForm({ ...examForm, term_id: e.target.value })}>{overview.terms.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}</select></label>
              <label>Name<input required value={examForm.name} onChange={(e) => setExamForm({ ...examForm, name: e.target.value })} placeholder="Midterm" /></label>
              <label>Full marks<input type="number" min="1" step="any" required value={examForm.max_marks} onChange={(e) => setExamForm({ ...examForm, max_marks: e.target.value })} /></label>
              <label>Weight<input type="number" min="0.01" step="any" required value={examForm.weight} onChange={(e) => setExamForm({ ...examForm, weight: e.target.value })} /></label>
              <label>Date<input type="date" value={examForm.held_on || ''} onChange={(e) => setExamForm({ ...examForm, held_on: e.target.value })} /></label>
            </div>
            <p className="muted small">Weights are shares: Midterm 40 and Final 60 means the final counts for 60% of the term.</p>
            <div className="actions"><button className="primary" disabled={busy}>Save</button><button type="button" className="ghost" onClick={() => setExamForm(null)}>Cancel</button></div>
          </form>
        </Modal>
      )}

      {scale && (
        <Modal title="Grade scale" onClose={() => setScale(null)}>
          <form className="stack" onSubmit={(e) => { e.preventDefault(); saveScale(); }}>
            <p className="muted small">Each grade starts at its lowest percent. The lowest grade must start at 0%.</p>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Grade</th><th>From %</th><th>Remark</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {scale.map((b, i) => (
                    <tr key={i}>
                      <td><input aria-label="Grade" maxLength={10} style={{ width: '6rem' }} value={b.grade} onChange={(e) => setScale(scale.map((x, j) => j === i ? { ...x, grade: e.target.value } : x))} /></td>
                      <td><input aria-label="From percent" type="number" min="0" max="100" step="any" style={{ width: '6rem' }} value={b.min_percent} onChange={(e) => setScale(scale.map((x, j) => j === i ? { ...x, min_percent: e.target.value } : x))} /></td>
                      <td><input aria-label="Remark" value={b.remark || ''} onChange={(e) => setScale(scale.map((x, j) => j === i ? { ...x, remark: e.target.value } : x))} placeholder="Excellent" /></td>
                      <td><button type="button" className="ghost small" onClick={() => setScale(scale.filter((_, j) => j !== i))}>Remove</button></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <div className="actions">
              <button type="button" onClick={() => setScale([...scale, { min_percent: '', grade: '', remark: '' }])}>Add a grade</button>
              <button className="primary" disabled={busy}>Save scale</button>
              <button type="button" className="ghost" onClick={() => setScale(null)}>Cancel</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}
