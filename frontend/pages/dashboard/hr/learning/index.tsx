import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import HrNav from '@/components/HrNav';
import { CourseForm } from '@/components/LearningForms';
import ScormUpload from '@/components/ScormUpload';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { COMPLIANCE, TRAINING_STATES } from '@/lib/people';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/people.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Learning() {
  return <AppShell><LearningApp /></AppShell>;
}

type Tab = 'mine' | 'courses' | 'compliance';

function LearningApp() {
  const router = useRouter();
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('mine');
  const [adding, setAdding] = useState(false);
  const [uploading, setUploading] = useState(false);

  const load = async () => {
    try {
      const result = await rpc('learning', 'overview');
      setData(result);
      setError('');
      return result;
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => {
    load().then((result) => {
      const wanted = router.query.tab;
      if (wanted === 'compliance' || wanted === 'courses' || wanted === 'mine') setTab(wanted);
      else if (result?.is_manager && !result.mine.assignments.length) setTab('courses');
    });
  }, []);

  if (error && !data) return <div className="stack"><HrNav /><ErrorNotice message={error} onRetry={() => load()} /></div>;
  const manager = data?.is_manager;

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Learning</h1>
          <p className="muted">Training courses, who has done them, and certificates that need renewing.</p>
        </div>
        {manager && (
          <div className="row-actions">
            <button onClick={() => setUploading(true)}>Upload SCORM course</button>
            <button className="primary" onClick={() => setAdding(true)}>New course</button>
          </div>
        )}
      </div>

      {!data ? <><SkeletonStats count={4} /><SkeletonTable rows={4} columns={4} /></> : (
        <>
          {manager && (
            <div className="stats">
              <div className="card"><div className="stat-label">Training to do</div><div className="stat-value">{data.totals.open}</div></div>
              <button type="button" className="card stat-link" style={{ textAlign: 'left' }} onClick={() => setTab('compliance')}>
                <div className="stat-label">Overdue</div><div className="stat-value">{data.totals.overdue}</div>
              </button>
              <div className="card"><div className="stat-label">Finished in the last 30 days</div><div className="stat-value">{data.totals.completed_30}</div></div>
              <div className="card"><div className="stat-label">Certificates expiring in 30 days</div><div className="stat-value">{data.totals.expiring}</div></div>
            </div>
          )}

          {manager && (data.totals.overdue > 0 || data.totals.expiring > 0) && (
            <p className="notice" role="status"><strong>Needs attention:</strong> {[data.totals.overdue > 0 && `${data.totals.overdue} overdue`, data.totals.expiring > 0 && `${data.totals.expiring} certificates expiring in 30 days`].filter(Boolean).join(', ')}. <button type="button" className="link" onClick={() => setTab('compliance')}>See required training</button></p>
          )}

          <div className="tabs" role="tablist">
            <button role="tab" aria-selected={tab === 'mine'} className={tab === 'mine' ? 'active' : ''} onClick={() => setTab('mine')}>My training</button>
            {manager && <button role="tab" aria-selected={tab === 'courses'} className={tab === 'courses' ? 'active' : ''} onClick={() => setTab('courses')}>Courses</button>}
            {manager && <button role="tab" aria-selected={tab === 'compliance'} className={tab === 'compliance' ? 'active' : ''} onClick={() => setTab('compliance')}>Required training</button>}
          </div>

          {tab === 'mine' && <Mine mine={data.mine} />}
          {tab === 'courses' && manager && <Courses courses={data.courses} onAdd={() => setAdding(true)} />}
          {tab === 'compliance' && manager && <Compliance onChanged={load} />}
        </>
      )}

      {uploading && <ScormUpload onClose={() => setUploading(false)} onDone={(course) => router.push(`/dashboard/hr/learning/scorm/${course.course_id}`)} />}
      {adding && <CourseForm onClose={() => setAdding(false)} onSaved={(course) => router.push(`/dashboard/hr/learning/${course.id}`)} />}
    </div>
  );
}

function Mine({ mine }: { mine: any }) {
  if (!mine.employee_id) {
    return (
      <div className="card">
        <EmptyState icon="hr" title="You are not linked to an employee record"
          line="Training is given to people in HR. Ask an owner or admin to link your login to your employee record on the People page." />
      </div>
    );
  }
  const open = mine.assignments.filter((row: any) => row.state !== 'completed');
  return (
    <div className="stack">
      {mine.assignments.length === 0 ? (
        <div className="card"><EmptyState icon="check" tone="done" title="Nothing to do" line="No training has been given to you yet." /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Course</th><th>Due</th><th>Progress</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {mine.assignments.map((row: any) => (
                <tr key={row.id}>
                  <td className="wrap"><strong>{row.title}</strong>{row.is_renewal && <span className="chip" style={{ marginLeft: 6 }}>Renewal</span>}
                    {row.summary && <div className="muted small">{row.summary}</div>}</td>
                  <td>{formatDate(row.due_date)} <span className={`badge ${TRAINING_STATES[row.state].badge}`}>{TRAINING_STATES[row.state].label}</span></td>
                  <td style={{ minWidth: 140 }}>
                    <div className={s.progress} aria-label={`${row.done} of ${row.lessons} lessons`}><span style={{ width: `${row.lessons ? (row.done / row.lessons) * 100 : 0}%` }} /></div>
                    <div className="muted small">{row.done} of {row.lessons} lessons</div>
                  </td>
                  <td className="row-actions"><Link className={`button small always ${row.state === 'completed' ? '' : 'primary'}`} href={`/dashboard/hr/learning/take/${row.id}`}>{row.state === 'completed' ? 'Review' : row.done ? 'Carry on' : 'Start'}</Link></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {open.length === 0 && mine.assignments.length > 0 && <p className="muted">All done. Nice work.</p>}
      {mine.certificates.length > 0 && (
        <div className="card stack">
          <h2 style={{ margin: 0 }}>My certificates</h2>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Course</th><th>Number</th><th>Issued</th><th>Expires</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {mine.certificates.map((row: any) => (
                  <tr key={row.id}>
                    <td>{row.course}</td><td>{row.number}</td><td>{formatDate(row.issued_on)}</td>
                    <td>{row.expires_on ? formatDate(row.expires_on) : 'Does not expire'}</td>
                    <td className="row-actions"><Link className="button small ghost always" href={`/dashboard/hr/learning/certificate/${row.id}`}>View</Link></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}
    </div>
  );
}

function Courses({ courses, onAdd }: { courses: any[]; onAdd: () => void }) {
  const router = useRouter();
  if (!courses.length) {
    return (
      <div className="card">
        <EmptyState icon="docs" title="No courses yet"
          line="Write lessons as text or link videos, add a short quiz if you like, then give the course to people or whole departments."
          action={{ label: 'New course', onClick: onAdd }} />
      </div>
    );
  }
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th>Course</th><th>Status</th><th className="num">Lessons</th><th>Quiz</th><th className="num">Done</th><th className="num">Overdue</th></tr></thead>
        <tbody>
          {courses.map((row) => (
            <tr key={row.id} style={{ cursor: 'pointer' }} onClick={() => router.push(`/dashboard/hr/learning/${row.id}`)}>
              <td className="wrap"><Link href={`/dashboard/hr/learning/${row.id}`} onClick={(e) => e.stopPropagation()}><strong>{row.title}</strong></Link>
                <div className={s.chips}>{row.is_required && <span className="chip">Required</span>}{row.valid_months && <span className="chip">Renew every {row.valid_months} months</span>}</div></td>
              <td><span className={`badge ${row.status === 'published' ? 'active' : row.status === 'archived' ? 'closed' : 'draft'}`}>{row.status === 'published' ? 'Published' : row.status === 'archived' ? 'Archived' : 'Draft'}</span></td>
              <td className="num">{row.lessons}</td>
              <td>{row.pass_mark ? `${row.questions} questions, pass at ${row.pass_mark}%` : <span className="muted">None</span>}</td>
              <td className="num">{row.completed} of {row.assigned}</td>
              <td className="num">{Number(row.overdue) ? <span className="badge overdue">{row.overdue}</span> : '—'}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function Compliance({ onChanged }: { onChanged: () => void }) {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const load = () => rpc('learning', 'compliance').then(setData).catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  const { busy, run } = useSubmit();
  const giveMissing = (course: any) => run(async () => {
    const missing = data.people.filter((row: any) => ['missing', 'expired'].includes(row.cells?.[course.id]?.state) && !row.cells?.[course.id]?.assignment_id);
    if (!missing.length) return;
    if (!(await confirmDialog(`Give ${course.title} to ${missing.length} ${missing.length === 1 ? 'person' : 'people'} who don't have it?`))) return;
    try {
      const result = await rpc('learning', 'assign', { p_course: course.id, p_data: { employee_ids: missing.map((row: any) => row.employee_id) } });
      toast.success(`Given to ${result.added} ${result.added === 1 ? 'person' : 'people'}`, { detail: `Due ${formatDate(result.due_date)}.` });
      await load();
      onChanged();
    } catch (err: any) {
      toast.error('Could not give the course', { detail: err.message });
    }
  });

  if (error) return <ErrorNotice message={error} onRetry={() => load()} />;
  if (!data) return <SkeletonTable rows={5} columns={4} />;
  if (!data.courses.length) {
    return (
      <div className="card">
        <EmptyState icon="check" title="No required training yet"
          line="Tick Required on a published course and everyone shows here, so you can see who is up to date, due or overdue." />
      </div>
    );
  }
  const behind = data.people.filter((row: any) => Object.values(row.cells || {}).some((cell: any) => ['overdue', 'expired'].includes(cell.state)));
  return (
    <div className="stack">
      <p className="muted" style={{ margin: 0 }}>
        {behind.length ? `${behind.length} ${behind.length === 1 ? 'person is' : 'people are'} overdue or expired on required training.` : 'Everyone is up to date or within their due date.'}
      </p>
      <div className="card table-wrap">
        <table className={s.matrix}>
          <thead>
            <tr>
              <th>Person</th>
              {data.courses.map((course: any) => (
                <th key={course.id} className={s.course}>
                  <Link href={`/dashboard/hr/learning/${course.id}`}>{course.title}</Link>
                  <div><button className="small ghost" disabled={busy} onClick={() => giveMissing(course)}>Give to people without it</button></div>
                </th>
              ))}
            </tr>
          </thead>
          <tbody>
            {data.people.map((row: any) => (
              <tr key={row.employee_id}>
                <td className="wrap"><strong>{row.first_name} {row.last_name}</strong><div className="muted small">{[row.job_title, row.department].filter(Boolean).join(' · ')}</div></td>
                {data.courses.map((course: any) => {
                  const cell = row.cells?.[course.id] || { state: 'missing' };
                  const word = COMPLIANCE[cell.state];
                  const when = cell.state === 'done' || cell.state === 'expiring' ? (cell.expires_on ? `until ${formatDate(cell.expires_on)}` : '')
                    : cell.state === 'expired' ? `on ${formatDate(cell.expires_on)}` : cell.due_date ? `by ${formatDate(cell.due_date)}` : '';
                  return (
                    <td key={course.id}>
                      {cell.assignment_id ? <Link href={`/dashboard/hr/learning/take/${cell.assignment_id}`}><span className={`badge ${word.badge}`}>{word.label}</span></Link>
                        : <span className={`badge ${word.badge}`}>{word.label}</span>}
                      {when && <div className="muted small">{when}</div>}
                    </td>
                  );
                })}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="muted small">Certificates that are about to expire get a renewal course given automatically, and people get an alert. Overdue training sends an alert once.</p>
    </div>
  );
}
