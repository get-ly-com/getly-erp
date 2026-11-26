import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import SchoolNav from '@/components/SchoolNav';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, queryId } from '@/lib/api';
import { rpc } from '@/lib/db';

// A student's exam report card for one term: every exam per subject, the weighted result, the school's grade and class position.
// Laid out to print on one page.
export default function ExamCard() {
  return <AppShell><ExamCardApp /></AppShell>;
}

type Card = {
  school: string; student: { id: string; name: string } | null; class: string | null; teacher: string | null; roll_no: string | null;
  term: { id: string; name: string; starts_on: string | null; ends_on: string | null } | null;
  exams: { id: string; name: string; weight: number; max_marks: number }[];
  subjects: { id: string; name: string; percent: number | null; grade: string | null; exams: Record<string, { marks: number | null; absent: boolean; max: number }> }[];
  percent: number | null; grade: string | null; position: number | null; class_size: number | null;
  bands: { min_percent: number; grade: string; remark: string | null }[];
  attendance: { days: number; present: number; absent: number } | null;
};

function ExamCardApp() {
  const router = useRouter();
  const contact = queryId(router.query.contact);
  const term = queryId(router.query.term);
  const [card, setCard] = useState<Card | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    if (!contact || !term) return;
    rpc<Card>('learning', 'school_exam_card', { p_contact: contact, p_term: term }).then(setCard).catch((err) => setError(err.message));
  }, [contact, term]);

  const remark = (grade: string | null) => card?.bands.find((b) => b.grade === grade)?.remark;
  const totalWeight = card ? card.exams.reduce((s, e) => s + Number(e.weight), 0) : 0;
  const att = card?.attendance;

  return (
    <div className="stack">
      <SchoolNav />
      <div className="actions no-print">
        <Link href="/dashboard/school/exams">Back to exams</Link>
        <button className="primary" onClick={() => window.print()}>Print</button>
      </div>
      {error && <ErrorNotice message={error} onRetry={() => window.location.reload()} />}
      {router.isReady && !term && <ErrorNotice title="Pick a term first" message={"This link has no term in it. Open the card from Exams and choose the term there."} />}
      {router.isReady && !term && <p><Link href="/dashboard/school/exams">Go to exams</Link></p>}
      {!card ? (error ? null : <SkeletonTable rows={6} columns={5} />) : (
        <article className="card stack">
          <header>
            <p className="muted small">{card.school}</p>
            <h1>Report card: {card.student?.name}</h1>
            <p className="muted">
              {[card.term?.name, card.term?.starts_on && `${formatDate(card.term.starts_on)} to ${formatDate(card.term.ends_on)}`, card.class, card.roll_no && `Roll ${card.roll_no}`,
                card.teacher && `Class teacher ${card.teacher}`].filter(Boolean).join(' · ')}
            </p>
          </header>
          {card.subjects.length === 0 ? <p className="muted">No exam marks entered for this term yet.</p> : (
            <div className="table-wrap">
              <table>
                <thead>
                  <tr>
                    <th>Subject</th>
                    {card.exams.map((e) => <th key={e.id}>{e.name}<div className="muted small">out of {Number(e.max_marks)}, {totalWeight ? Math.round((100 * Number(e.weight)) / totalWeight) : 0}%</div></th>)}
                    <th>Result</th><th>Grade</th>
                  </tr>
                </thead>
                <tbody>
                  {card.subjects.map((s) => (
                    <tr key={s.id}>
                      <td>{s.name}</td>
                      {card.exams.map((e) => {
                        const m = s.exams?.[e.id];
                        return <td key={e.id}>{!m ? '—' : m.absent ? 'Absent' : Number(m.marks)}</td>;
                      })}
                      <td>{s.percent === null ? '—' : `${Number(s.percent)}%`}</td>
                      <td><strong>{s.grade || '—'}</strong>{remark(s.grade) && <div className="muted small">{remark(s.grade)}</div>}</td>
                    </tr>
                  ))}
                  <tr>
                    <td colSpan={card.exams.length + 1}><strong>Overall</strong></td>
                    <td><strong>{card.percent === null ? '—' : `${Number(card.percent)}%`}</strong></td>
                    <td><strong>{card.grade || '—'}</strong>{remark(card.grade) && <div className="muted small">{remark(card.grade)}</div>}</td>
                  </tr>
                </tbody>
              </table>
            </div>
          )}
          {card.position && <p>Position in class: <strong>{card.position}</strong> of {card.class_size}.</p>}
          {att && att.days > 0 && <p>Attendance this term: <strong>{att.present} of {att.days}</strong> days ({Math.round((100 * att.present) / att.days)}%){att.absent ? `, ${att.absent} absent` : ''}.</p>}
          {card.bands.length > 0 && <p className="muted small">Grades: {card.bands.map((b) => `${b.grade} ${Number(b.min_percent)}%+${b.remark ? ` (${b.remark})` : ''}`).join(', ')}</p>}
          <footer className="form-grid" style={{ marginTop: '3rem' }}>
            <p className="muted small">Class teacher’s signature ____________________</p>
            <p className="muted small">Principal’s signature ____________________</p>
            <p className="muted small">Parent’s signature ____________________</p>
          </footer>
        </article>
      )}
    </div>
  );
}
