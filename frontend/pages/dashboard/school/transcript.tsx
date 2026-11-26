import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import SchoolNav from '@/components/SchoolNav';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, queryId } from '@/lib/api';
import { rpc } from '@/lib/db';
import st from '@/styles/school.module.css';

// Multi-year transcript: every term a student has marks for, grouped by the class they were in. Built from the
// marks themselves, so it stays open for graduates, leavers and students no longer in any class.
export default function Transcript() {
  return <AppShell><TranscriptApp /></AppShell>;
}

type StudentStatus = 'enrolled' | 'graduated' | 'left' | 'no_class';
type Row = { contact_id: string; name: string; status: StudentStatus; classes: string[] | null; left_on: string | null; last_class: string | null; terms: number };
type Term = { id: string; name: string; starts_on: string | null; ends_on: string | null; total: number | null; out_of: number | null; percent: number | null; grade: string | null;
  subjects: { name: string; max_marks: number; marks: number | null; grade: string | null; comment: string | null }[];
  attendance: { days: number; present: number; absent: number } | null;
  behaviour: { merits: number; merit_points: number; incidents: number; incident_points: number } | null };
type Year = { class_id: string | null; class: string; year_label: string | null; from: string | null; to: string | null; percent: number | null; grade: string | null; terms: Term[] };
type Data = { school: string; student: { id: string; name: string }; status: StudentStatus; classes: string[]; first_enrolled: string | null;
  leaver: { reason: string; left_on: string; last_class: string | null } | null; years: Year[]; overall: { terms: number; percent: number | null; grade: string | null } | null;
  history: { on: string; run: string | null; action: string; from_class: string | null; to_class: string | null }[]; printed_on: string };

const STATUS: Record<StudentStatus, [string, string]> = {
  enrolled: ['In a class', 'paid'], graduated: ['Graduated', 'sent'], left: ['Left', 'overdue'], no_class: ['Not in a class', 'pending']
};
const MOVE: Record<string, string> = { promote: 'Moved up', repeat: 'Repeated the year', graduate: 'Graduated', leave: 'Left' };
const yearRange = (from: string | null, to: string | null) => {
  const a = from ? new Date(`${from}T00:00:00`).getFullYear() : null; const b = to ? new Date(`${to}T00:00:00`).getFullYear() : null;
  return a && b ? (a === b ? String(a) : `${a} to ${b}`) : a || b ? String(a || b) : '';
};

function TranscriptApp() {
  const router = useRouter();
  const student = queryId(router.query.student);
  return student ? <TranscriptView contact={student} /> : <StudentList />;
}

function StudentList() {
  const [q, setQ] = useState('');
  const [filter, setFilter] = useState<'all' | StudentStatus>('all');
  const [rows, setRows] = useState<Row[] | null>(null);
  const [error, setError] = useState('');
  const load = (search = q) => rpc<Row[]>('learning', 'school_transcript_students', { p_search: search || null })
    .then((r) => { setRows(r); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { const t = setTimeout(() => load(q), 250); return () => clearTimeout(t); }, [q]);
  const shown = (rows || []).filter((r) => filter === 'all' || r.status === filter);

  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head">
        <div>
          <h1>Transcripts</h1>
          <p className="muted">A student&rsquo;s results across every year at the school, ready to print. Graduates and leavers keep their transcript.</p>
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={() => load()} />}
      <div className="card form-grid">
        <label>Search<input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Student name, email or last class" /></label>
        <label>Show
          <select value={filter} onChange={(e) => setFilter(e.target.value as typeof filter)}>
            <option value="all">Everyone</option>
            <option value="enrolled">Current students</option>
            <option value="graduated">Graduates</option>
            <option value="left">Leavers</option>
            <option value="no_class">Not in a class</option>
          </select>
        </label>
      </div>
      {!rows ? (error ? null : <SkeletonTable rows={6} columns={4} />) : shown.length === 0 ? (
        <div className="card"><EmptyState icon="search" title={q ? 'No students match' : 'No students yet'} line="Students appear here once they are in a class or have marks." /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Student</th><th>Status</th><th className={st.wide}>Class</th><th className="num">Terms with marks</th><th><span className="sr-only">Open</span></th></tr></thead>
            <tbody>{shown.map((r) => (
              <tr key={r.contact_id}>
                <td><strong>{r.name}</strong></td>
                <td><span className={`badge ${STATUS[r.status][1]}`}>{STATUS[r.status][0]}</span>{r.left_on && <div className="muted small">{formatDate(r.left_on)}</div>}</td>
                <td className={`small ${st.wide}`}>{r.classes?.join(', ') || (r.last_class ? <span className="muted">Last class {r.last_class}</span> : '')}</td>
                <td className="num">{r.terms}</td>
                <td><Link className={st.rowLink} href={`/dashboard/school/transcript?student=${r.contact_id}`}>Open transcript</Link></td>
              </tr>
            ))}</tbody>
          </table>
        </div>
      )}
    </div>
  );
}

function TranscriptView({ contact }: { contact: string }) {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const load = () => rpc<Data>('learning', 'school_transcript', { p_contact: contact }).then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { setData(null); load(); }, [contact]);

  return (
    <div className="stack">
      <SchoolNav />
      <div className="actions no-print">
        <Link href="/dashboard/school/transcript">Back to transcripts</Link>
        <button className="primary" disabled={!data} onClick={() => window.print()}>Print</button>
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!data ? (error ? null : <SkeletonTable rows={8} columns={4} />) : (
        <article className="card stack">
          <header>
            <p className="muted small">{data.school}</p>
            <h1>Transcript: {data.student.name}</h1>
            <p className="muted">
              {[STATUS[data.status][0],
                data.classes.length ? data.classes.join(', ') : null,
                data.leaver && `${data.leaver.reason === 'graduated' ? 'Graduated' : 'Left'} on ${formatDate(data.leaver.left_on)}${data.leaver.last_class ? ` from ${data.leaver.last_class}` : ''}`,
                data.first_enrolled && `First enrolled ${formatDate(data.first_enrolled)}`].filter(Boolean).join(' · ')}
            </p>
          </header>

          {data.overall && data.overall.terms > 0 && (
            <div className="stats">
              <div className="card"><span className="muted small">Terms</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{data.overall.terms}</strong></div>
              <div className="card"><span className="muted small">Overall</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{data.overall.percent ?? '—'}{data.overall.percent !== null ? '%' : ''}</strong>
                {data.overall.grade && <span className="muted small">Grade {data.overall.grade}</span>}</div>
            </div>
          )}

          {data.years.length === 0 ? (
            <EmptyState icon="docs" title="No marks recorded yet" line="Marks entered on report cards for any term show here, year by year." />
          ) : data.years.map((y, i) => (
            <section key={`${y.class_id}-${i}`} className="stack" style={{ breakInside: 'avoid' }}>
              <h2 style={{ margin: 0 }}>{y.class}{y.year_label && !y.class.includes(y.year_label) ? ` (${y.year_label})` : ''}
                <span className="muted small" style={{ fontWeight: 'normal' }}>{' '}{yearRange(y.from, y.to)}{y.percent !== null ? ` · ${y.percent}%` : ''}{y.grade ? ` · grade ${y.grade}` : ''}</span></h2>
              {y.terms.map((t) => (
                <div key={t.id} className="table-wrap">
                  <table>
                    <caption style={{ textAlign: 'left', fontWeight: 600, padding: '0 0 var(--s-2)' }}>
                      {t.name}{t.starts_on && t.ends_on ? <span className="muted small" style={{ fontWeight: 'normal' }}> {formatDate(t.starts_on)} to {formatDate(t.ends_on)}</span> : null}
                    </caption>
                    <thead><tr><th>Subject</th><th className="num">Marks</th><th className="num">Out of</th><th>Grade</th><th className={st.wide}>Comment</th></tr></thead>
                    <tbody>
                      {t.subjects.map((s) => (
                        <tr key={s.name}><td>{s.name}</td><td className="num">{s.marks ?? '—'}</td><td className="num">{s.max_marks}</td><td>{s.grade || ''}</td><td className={`small ${st.wide}`}>{s.comment || ''}</td></tr>
                      ))}
                      <tr>
                        <td><strong>Total</strong></td><td className="num"><strong>{t.total ?? '—'}</strong></td><td className="num">{t.out_of ?? ''}</td>
                        <td><strong>{t.grade || ''}</strong></td>
                        <td className={`small ${st.wide}`}>
                          {[t.percent !== null ? `${t.percent}%` : null,
                            t.attendance && t.attendance.days > 0 ? `Attendance ${t.attendance.present} of ${t.attendance.days} days` : null,
                            t.behaviour ? `${t.behaviour.merits} merits, ${t.behaviour.incidents} incidents` : null].filter(Boolean).join(' · ')}
                        </td>
                      </tr>
                    </tbody>
                  </table>
                </div>
              ))}
            </section>
          ))}

          {data.history.length > 0 && (
            <section className="stack" style={{ breakInside: 'avoid' }}>
              <h2 style={{ margin: 0 }}>Class history</h2>
              <ul className="small" style={{ margin: 0 }}>
                {data.history.map((h, i) => (
                  <li key={i}>{formatDate(h.on)}: {MOVE[h.action] || h.action}{h.from_class ? ` from ${h.from_class}` : ''}{h.to_class ? ` to ${h.to_class}` : ''}{h.run ? ` (${h.run})` : ''}</li>
                ))}
              </ul>
            </section>
          )}

          <footer className="form-grid" style={{ marginTop: '3rem' }}>
            <p className="muted small">Printed {formatDate(data.printed_on)}</p>
            <p className="muted small">Head teacher&rsquo;s signature ____________________</p>
          </footer>
        </article>
      )}
    </div>
  );
}
