import Link from 'next/link';
import st from '@/styles/school.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import SchoolNav, { className, Overview } from '@/components/SchoolNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Enter marks for one class, term and subject; then print each student's report card
export default function ReportCards() {
  return <AppShell><ReportCardsApp /></AppShell>;
}

type Row = { contact_id: string; name: string; roll_no: string | null; marks: number | null; grade: string | null; comment: string | null };

function ReportCardsApp() {
  const [overview, setOverview] = useState<Overview | null>(null);
  const [pick, setPick] = useState({ class: '', term: '', subject: '' });
  const [rows, setRows] = useState<Row[] | null>(null);
  const [edits, setEdits] = useState<Record<string, { marks: string; grade: string; comment: string }>>({});
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    rpc<Overview>('learning', 'school_overview').then((data) => {
      setOverview(data);
      setPick({ class: data.classes.find((c) => c.is_active)?.id || '', term: data.terms[0]?.id || '', subject: data.subjects[0]?.id || '' });
    }).catch((err) => setError(err.message));
  }, []);

  const load = async () => {
    if (!pick.class || !pick.term || !pick.subject) return;
    try {
      setRows(null);
      setRows(await rpc<Row[]>('learning', 'school_marksheet', { p_class: pick.class, p_term: pick.term, p_subject: pick.subject }));
      setEdits({});
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, [pick.class, pick.term, pick.subject]);

  const subject = overview?.subjects.find((s) => s.id === pick.subject);
  const value = (r: Row) => edits[r.contact_id] || { marks: r.marks === null ? '' : String(Number(r.marks)), grade: r.grade || '', comment: r.comment || '' };
  const edit = (r: Row, patch: Partial<{ marks: string; grade: string; comment: string }>) =>
    setEdits({ ...edits, [r.contact_id]: { ...value(r), ...patch } });

  const save = () => run(async () => {
    try {
      const marks = Object.entries(edits).filter(([, v]) => v.marks !== '').map(([contact_id, v]) => ({ contact_id, marks: Number(v.marks), grade: v.grade, comment: v.comment }));
      const n = await rpc<number>('learning', 'school_save_marks', { p_class: pick.class, p_term: pick.term, p_subject: pick.subject, p_marks: marks });
      toast.success('Marks saved', { detail: `${n} ${n === 1 ? 'student' : 'students'} in ${subject?.name}. A blank grade is worked out from the percentage.` });
      await load();
    } catch (err: any) {
      toast.error('Could not save the marks', { detail: err.message });
    }
  });

  const missing = overview && (!overview.classes.length || !overview.terms.length || !overview.subjects.length);

  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head">
        <div>
          <h1>Report cards</h1>
          <p className="muted">Enter marks subject by subject. Each student’s card adds up every subject for the term, with their attendance.</p>
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!overview ? (error ? null : <SkeletonTable rows={5} columns={4} />) : missing ? (
        <div className="card"><EmptyState icon="docs" title="Set up classes, terms and subjects first" line="Report cards need at least one class, one term and one subject." action={{ label: 'Go to classes', href: '/dashboard/school' }} /></div>
      ) : (
        <div className="card stack">
          <div className="form-grid">
            <label>Class<select value={pick.class} onChange={(e) => setPick({ ...pick, class: e.target.value })}>{overview.classes.filter((c) => c.is_active).map((c) => <option key={c.id} value={c.id}>{className(c)}</option>)}</select></label>
            <label>Term<select value={pick.term} onChange={(e) => setPick({ ...pick, term: e.target.value })}>{overview.terms.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}</select></label>
            <label>Subject<select value={pick.subject} onChange={(e) => setPick({ ...pick, subject: e.target.value })}>{overview.subjects.map((s) => <option key={s.id} value={s.id}>{s.name} (out of {Number(s.max_marks)})</option>)}</select></label>
          </div>
          {!rows ? <SkeletonTable rows={5} columns={4} /> : rows.length === 0 ? <p className="muted">This class has no students yet.</p> : (
            <>
              <p className="muted small" role="status" aria-live="polite">
                {(() => { const left = rows.filter((r) => value(r).marks === '' || value(r).marks === null || value(r).marks === undefined).length; const unsaved = Object.keys(edits).length; return `${rows.length - left} of ${rows.length} have marks${left ? ` · ${left} still to enter` : ''}${unsaved ? ` · ${unsaved} unsaved` : ''}`; })()}
              </p>
              <div className="table-wrap">
                <table>
                  <thead><tr><th className={st.wide}>Roll</th><th>Student</th><th>Marks</th><th>Grade</th><th className={st.wide}>Comment</th><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>
                    {rows.map((r) => (
                      <tr key={r.contact_id}>
                        <td className={st.wide}>{r.roll_no || '—'}</td>
                        <td><strong>{r.name}</strong></td>
                        <td><input aria-label={`Marks for ${r.name}`} type="number" min="0" max={subject ? Number(subject.max_marks) : undefined} step="any" style={{ width: '6rem' }}
                          value={value(r).marks} onChange={(e) => edit(r, { marks: e.target.value })} /></td>
                        <td><input aria-label={`Grade for ${r.name}`} style={{ width: '4rem' }} placeholder="Auto" value={value(r).grade} onChange={(e) => edit(r, { grade: e.target.value })} /></td>
                        <td className={st.wide}><input aria-label={`Comment for ${r.name}`} value={value(r).comment} onChange={(e) => edit(r, { comment: e.target.value })} /></td>
                        <td><Link href={`/dashboard/school/report-card/${r.contact_id}?term=${pick.term}`} aria-label={`Report card for ${r.name}`}>Report card</Link></td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
              <div className="actions"><button className="primary" disabled={busy || !Object.keys(edits).length} onClick={save}>{busy ? 'Saving…' : Object.keys(edits).length ? `Save ${Object.keys(edits).length} ${Object.keys(edits).length === 1 ? 'change' : 'changes'}` : 'Save marks'}</button></div>
            </>
          )}
        </div>
      )}
    </div>
  );
}
