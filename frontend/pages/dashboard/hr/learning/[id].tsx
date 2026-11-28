import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import HrNav from '@/components/HrNav';
import { AssignForm, CourseForm, LessonForm, QuestionForm } from '@/components/LearningForms';
import { QuestionResultLine, QuizResultsNote, QuizSummary, useQuizResults } from '@/components/QuizResults';
import Skeleton, { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, queryId } from '@/lib/api';
import { rpc } from '@/lib/db';
import { TRAINING_STATES } from '@/lib/people';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/people.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function CoursePage() {
  return <AppShell><CourseApp /></AppShell>;
}

type Tab = 'lessons' | 'quiz' | 'people';

function CourseApp() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('lessons');
  const [form, setForm] = useState<{ kind: string; row?: any } | null>(null);

  const load = async () => {
    if (!id) return;
    try {
      setData(await rpc('learning', 'course', { p_course: id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, [id]);
  const results = useQuizResults(id, data);

  const { busy, run } = useSubmit();
  const act = (work: () => Promise<unknown>, done?: string, question?: string) => run(async () => {
    if (question && !(await confirmDialog(question))) return;
    try {
      await work();
      await load();
      if (done) toast.success(done);
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
    }
  });
  const saved = async () => {
    setForm(null);
    await load();
  };

  if (!data) {
    return (
      <div className="stack">
        <HrNav />
        {error ? <ErrorNotice message={error} onRetry={() => load()} /> : <><div className="card"><Skeleton width={300} height={26} /></div><SkeletonTable rows={4} columns={3} /></>}
      </div>
    );
  }

  const course = data.course;
  const live = data.assignments.filter((row: any) => row.status !== 'cancelled');
  const status = (next: string, done: string, question?: string) => act(() => rpc('learning', 'set_course_status', { p_course: course.id, p_status: next }), done, question);

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <div className="muted small"><Link href="/dashboard/hr/learning?tab=courses">Learning</Link> / Course</div>
          <h1 style={{ margin: '4px 0' }}>{course.title}</h1>
          <div className={s.chips}>
            <span className={`badge ${course.status === 'published' ? 'active' : course.status === 'archived' ? 'closed' : 'draft'}`}>
              {course.status === 'published' ? 'Published' : course.status === 'archived' ? 'Archived' : 'Draft'}</span>
            {course.is_required && <span className="chip">Required</span>}
            <span className="chip">{course.pass_mark ? `Quiz, pass at ${course.pass_mark}%` : 'No quiz'}</span>
            <span className="chip">{course.valid_months ? `Certificate lasts ${course.valid_months} months` : 'Certificate does not expire'}</span>
          </div>
          {course.summary && <p className="muted" style={{ marginTop: 8 }}>{course.summary}</p>}
        </div>
        <div className="row-actions">
          <button onClick={() => setForm({ kind: 'course' })}>Settings</button>
          {course.status === 'draft' && live.length === 0 && (
            <button className="danger" disabled={busy} onClick={() => act(async () => {
              await rpc('learning', 'delete_course', { p_course: course.id });
              router.push('/dashboard/hr/learning?tab=courses');
            }, 'Course deleted', 'Delete this course?')}>Delete</button>
          )}
          {course.status === 'published' && <button disabled={busy} onClick={() => status('archived', 'Course archived', 'Archive this course? Training people have not finished is cancelled.')}>Archive</button>}
          {course.status === 'archived' && <button disabled={busy} onClick={() => status('draft', 'Back to draft')}>Back to draft</button>}
          {course.status === 'draft' && <button className="primary" disabled={busy} onClick={() => status('published', 'Course published')}>Publish</button>}
          {course.status === 'published' && <button className="primary" onClick={() => setForm({ kind: 'assign' })}>Give to people</button>}
        </div>
      </div>

      <div className="tabs" role="tablist">
        <button role="tab" aria-selected={tab === 'lessons'} className={tab === 'lessons' ? 'active' : ''} onClick={() => setTab('lessons')}>Lessons ({data.lessons.length})</button>
        <button role="tab" aria-selected={tab === 'quiz'} className={tab === 'quiz' ? 'active' : ''} onClick={() => setTab('quiz')}>Quiz ({data.questions.length})</button>
        <button role="tab" aria-selected={tab === 'people'} className={tab === 'people' ? 'active' : ''} onClick={() => setTab('people')}>People ({live.length})</button>
      </div>

      {tab === 'lessons' && (
        <div className="stack">
          {data.lessons.length === 0 ? (
            <div className="card"><EmptyState icon="docs" title="No lessons yet" line="Write a short lesson or paste a video link. You need at least one to publish."
              action={{ label: 'Add lesson', onClick: () => setForm({ kind: 'lesson' }) }} /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>#</th><th>Lesson</th><th>Has</th><th className="num">Minutes</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {data.lessons.map((lesson: any, i: number) => (
                    <tr key={lesson.id}>
                      <td>{i + 1}</td>
                      <td className="wrap"><strong>{lesson.title}</strong>{lesson.body && <div className="muted small">{lesson.body.slice(0, 120)}{lesson.body.length > 120 ? '…' : ''}</div>}</td>
                      <td>{[lesson.body && 'Text', lesson.video_url && 'Video'].filter(Boolean).join(' and ')}</td>
                      <td className="num">{lesson.minutes || '—'}</td>
                      <td>
                        <div className="row-actions">
                          <button className="small ghost" aria-label="Move up" disabled={busy || i === 0} onClick={() => act(() => rpc('learning', 'move_lesson', { p_lesson: lesson.id, p_up: true }))}>Up</button>
                          <button className="small ghost" aria-label="Move down" disabled={busy || i === data.lessons.length - 1} onClick={() => act(() => rpc('learning', 'move_lesson', { p_lesson: lesson.id, p_up: false }))}>Down</button>
                          <button className="small" onClick={() => setForm({ kind: 'lesson', row: lesson })}>Edit</button>
                          <button className="small danger" disabled={busy} onClick={() => act(() => rpc('learning', 'delete_lesson', { p_lesson: lesson.id }), 'Lesson deleted', `Delete ${lesson.title}?`)}>Delete</button>
                        </div>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          {data.lessons.length > 0 && <div><button onClick={() => setForm({ kind: 'lesson' })}>Add lesson</button></div>}
        </div>
      )}

      {tab === 'quiz' && (
        <div className="stack">
          {!course.pass_mark && <p className="notice">This course has no pass mark, so the quiz is not used. Set a pass mark in Settings to turn it on.</p>}
          <QuizSummary data={results} />
          {data.questions.length === 0 ? (
            <div className="card"><EmptyState icon="check" title="No questions yet" line="A few multiple choice questions help people check they understood."
              action={{ label: 'Add question', onClick: () => setForm({ kind: 'question' }) }} /></div>
          ) : (
            <div className="card stack">
              {data.questions.map((question: any, i: number) => (
                <div key={question.id} className={s.question}>
                  <div style={{ display: 'flex', justifyContent: 'space-between', gap: 12 }}>
                    <strong>{i + 1}. {question.prompt}</strong>
                    <div className="row-actions">
                      <button className="small" onClick={() => setForm({ kind: 'question', row: question })}>Edit</button>
                      <button className="small danger" disabled={busy} onClick={() => act(() => rpc('learning', 'delete_question', { p_question: question.id }), 'Question deleted', 'Delete this question?')}>Delete</button>
                    </div>
                  </div>
                  <ol style={{ margin: 0, paddingLeft: 20 }}>
                    {question.options.map((option: string, j: number) => (
                      <li key={j} style={{ fontWeight: j === question.answer ? 600 : 400 }}>{option}{j === question.answer && <span className="badge done" style={{ marginLeft: 8 }}>Right answer</span>}</li>
                    ))}
                  </ol>
                  <QuestionResultLine row={results?.questions.find((row) => row.id === question.id)} />
                </div>
              ))}
              <QuizResultsNote data={results} />
            </div>
          )}
          {data.questions.length > 0 && <div><button onClick={() => setForm({ kind: 'question' })}>Add question</button></div>}
        </div>
      )}

      {tab === 'people' && (
        data.assignments.length === 0 ? (
          <div className="card"><EmptyState icon="team" title="Not given to anyone yet"
            line={course.status === 'published' ? 'Give it to people or whole departments, with a due date.' : 'Publish the course first, then give it to people.'}
            action={course.status === 'published' ? { label: 'Give to people', onClick: () => setForm({ kind: 'assign' }) } : undefined} /></div>
        ) : (
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Person</th><th>Due</th><th>Progress</th><th className="num">Best score</th><th>Certificate</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {data.assignments.map((row: any) => (
                  <tr key={row.id}>
                    <td className="wrap"><strong>{row.first_name} {row.last_name}</strong>{row.is_renewal && <span className="chip" style={{ marginLeft: 6 }}>Renewal</span>}
                      <div className="muted small">{[row.job_title, row.department].filter(Boolean).join(' · ')}</div></td>
                    <td>{formatDate(row.due_date)} <span className={`badge ${TRAINING_STATES[row.state].badge}`}>{TRAINING_STATES[row.state].label}</span></td>
                    <td>{row.done} of {data.lessons.length} lessons{row.completed_how === 'recorded' && <div className="muted small">Recorded as done</div>}</td>
                    <td className="num">{row.best_score === null ? '—' : `${row.best_score}%`}</td>
                    <td>{row.certificate ? <Link href={`/dashboard/hr/learning/certificate/${row.certificate.id}`}>{row.certificate.number}</Link> : '—'}
                      {row.certificate?.expires_on && <div className="muted small">Until {formatDate(row.certificate.expires_on)}</div>}</td>
                    <td>
                      <div className="row-actions">
                        <Link className="button small ghost always" href={`/dashboard/hr/learning/take/${row.id}`}>Open</Link>
                        {row.status === 'assigned' && (
                          <>
                            <button className="small" disabled={busy} onClick={() => {
                              const next = window.prompt('New due date (YYYY-MM-DD)', row.due_date);
                              if (next) act(() => rpc('learning', 'update_assignment', { p_assignment: row.id, p_data: { due_date: next } }), 'Due date changed');
                            }}>Change date</button>
                            <button className="small" disabled={busy} onClick={() => act(() => rpc('learning', 'record_completion', { p_assignment: row.id }),
                              'Recorded as done', `Record that ${row.first_name} finished this training elsewhere, for example in a classroom? A certificate is issued.`)}>Record as done</button>
                            <button className="small ghost" disabled={busy} onClick={() => act(() => rpc('learning', 'update_assignment', { p_assignment: row.id, p_data: { cancel: true } }),
                              'Training cancelled', `Cancel this training for ${row.first_name}?`)}>Cancel</button>
                          </>
                        )}
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )
      )}

      {form?.kind === 'course' && <CourseForm course={course} onClose={() => setForm(null)} onSaved={saved} />}
      {form?.kind === 'lesson' && <LessonForm courseId={course.id} lesson={form.row} onClose={() => setForm(null)} onSaved={saved} />}
      {form?.kind === 'question' && <QuestionForm courseId={course.id} question={form.row} onClose={() => setForm(null)} onSaved={saved} />}
      {form?.kind === 'assign' && <AssignForm course={course} onClose={() => setForm(null)} onSaved={async () => { await saved(); setTab('people'); }} />}
    </div>
  );
}
