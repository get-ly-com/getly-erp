import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import { celebrate } from '@/components/Celebrate';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import Skeleton, { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, queryId } from '@/lib/api';
import { rpc, rpcMaybe } from '@/lib/db';
import { TRAINING_STATES, embedUrl } from '@/lib/people';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/people.module.css';

export default function TakePage() {
  return <AppShell><TakeApp /></AppShell>;
}

function TakeApp() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [step, setStep] = useState(0);
  const [answers, setAnswers] = useState<Record<string, number>>({});
  const [result, setResult] = useState<any>(null);

  const load = async (keepStep = false) => {
    if (!id) return;
    try {
      const next = await rpc('learning', 'take', { p_assignment: id });
      // SCORM courses have no lessons here; they play on their own page
      if (!next.lessons.length && !keepStep) {
        const scorm = await rpcMaybe('learning', 'scorm_launch', { p_id: id }).catch(() => null);
        if (scorm) { router.replace(`/dashboard/hr/learning/scorm/${id}`); return; }
      }
      setData(next);
      if (!keepStep) {
        const firstOpen = next.lessons.findIndex((lesson: any) => !lesson.done);
        setStep(firstOpen === -1 ? next.lessons.length : firstOpen);
      }
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, [id]);

  const { busy, run } = useSubmit();
  const finishLesson = (lesson: any) => run(async () => {
    try {
      const done = await rpc('learning', 'complete_lesson', { p_assignment: id, p_lesson: lesson.id });
      await load(true);
      if (done.completed) {
        toast.success('Training finished', { detail: 'Your certificate is ready.' });
        celebrate();
      }
      setStep(step + 1);
    } catch (err: any) {
      toast.error('Could not save', { detail: err.message });
    }
  });
  const submitQuiz = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const outcome = await rpc('learning', 'submit_quiz', { p_assignment: id, p_answers: answers });
        setResult(outcome);
        await load(true);
        if (outcome.completed) {
          toast.success(`You passed with ${outcome.score}%`, { detail: 'Your certificate is ready.' });
          celebrate();
        }
      } catch (err: any) {
        toast.error('Could not check your answers', { detail: err.message });
      }
    });
  };

  if (!data) {
    return (
      <div className="stack">
        <HrNav />
        {error ? <ErrorNotice message={error} onRetry={() => load()} /> : <div className="card"><Skeleton width={320} height={26} /><SkeletonText lines={5} /></div>}
      </div>
    );
  }

  const { assignment, course, lessons, questions, certificate } = data;
  const mine = assignment.is_mine;
  const doneCount = lessons.filter((lesson: any) => lesson.done).length;
  const allRead = doneCount === lessons.length;
  const hasQuiz = Boolean(course.pass_mark) && questions.length > 0;
  const finished = assignment.status === 'completed';
  const lesson = lessons[step];
  const state = TRAINING_STATES[assignment.state];

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <div className="muted small"><Link href="/dashboard/hr/learning">Learning</Link> / {mine ? 'My training' : assignment.person}</div>
          <h1 style={{ margin: '4px 0' }}>{course.title}</h1>
          <div className={s.chips}>
            <span className={`badge ${state.badge}`}>{state.label}</span>
            <span className="chip">Due {formatDate(assignment.due_date)}</span>
            <span className="chip">{doneCount} of {lessons.length} lessons</span>
            {hasQuiz && <span className="chip">Quiz, pass at {course.pass_mark}%</span>}
          </div>
        </div>
        {certificate && <Link className="button primary always" href={`/dashboard/hr/learning/certificate/${certificate.id}`}><Icon name="star" size={15} /> Certificate</Link>}
      </div>
      {!mine && <p className="notice">You are looking at {assignment.person}&apos;s training. Only they can mark lessons done or take the quiz.</p>}
      {finished && (
        <p className="notice">Finished on {formatDate(assignment.completed_at)}{assignment.completed_how === 'recorded' ? ' (recorded by an admin)' : ''}.
          {certificate?.expires_on ? ` The certificate lasts until ${formatDate(certificate.expires_on)}.` : ''}</p>
      )}
      <div className={s.progress} aria-hidden="true"><span style={{ width: `${lessons.length ? (doneCount / lessons.length) * 100 : 0}%` }} /></div>

      <div className={s.takeGrid}>
        <nav className="card" aria-label="Lessons">
          <ol className={s.steps}>
            {lessons.map((row: any, i: number) => (
              <li key={row.id}>
                <button type="button" aria-current={i === step ? 'step' : undefined} onClick={() => setStep(i)}>
                  <span className={`${s.dot} ${row.done ? s.done : ''}`}>{row.done ? '✓' : i + 1}</span>{row.title}
                </button>
              </li>
            ))}
            {hasQuiz && (
              <li>
                <button type="button" aria-current={step === lessons.length ? 'step' : undefined} onClick={() => setStep(lessons.length)}>
                  <span className={`${s.dot} ${finished ? s.done : ''}`}>{finished ? '✓' : '?'}</span>Quiz
                </button>
              </li>
            )}
          </ol>
        </nav>

        <div className="card">
          {lesson ? (
            <article className={s.lesson}>
              <div className={s.lessonHead}>
                <h2 style={{ margin: 0 }}>{lesson.title}</h2>
                {lesson.minutes && <span className="chip">{lesson.minutes} min</span>}
              </div>
              {lesson.video_url && (embedUrl(lesson.video_url) ? (
                <div className={s.video}><iframe src={embedUrl(lesson.video_url) as string} title={lesson.title} allow="encrypted-media; picture-in-picture; fullscreen" allowFullScreen /></div>
              ) : <p><a href={lesson.video_url} target="_blank" rel="noreferrer"><Icon name="external" size={14} /> Watch the video</a></p>)}
              {lesson.body && <p className={s.lessonBody}>{lesson.body}</p>}
              <div className="row-actions" style={{ justifyContent: 'flex-start' }}>
                {step > 0 && <button className="always" onClick={() => setStep(step - 1)}>Back</button>}
                {mine && !finished && !lesson.done && <button className="primary always" disabled={busy} onClick={() => finishLesson(lesson)}>Mark as done and continue</button>}
                {(lesson.done || finished || !mine) && step < lessons.length - (hasQuiz ? 0 : 1) && <button className="always" onClick={() => setStep(step + 1)}>Next</button>}
              </div>
            </article>
          ) : hasQuiz ? (
            <form onSubmit={submitQuiz} className="stack">
              <h2 style={{ margin: 0 }}>Quiz</h2>
              {!allRead && !finished && <p className="notice">Finish the lessons first. You can try the quiz now, but the course only completes when every lesson is done.</p>}
              {result && (
                <p className={result.passed ? 'notice' : 'error'}>
                  You got {result.right} of {result.total} ({result.score}%). {result.passed ? (result.completed ? 'You passed.' : 'You passed. Finish the lessons to complete the course.') : `You need ${result.pass_mark}% to pass. Read the lessons again and have another go.`}
                </p>
              )}
              {questions.map((question: any, i: number) => (
                <fieldset key={question.id} className={`${s.question} ${result && result.wrong.includes(question.id) ? s.wrong : ''}`} style={{ border: 0, margin: 0 }}>
                  <legend style={{ fontWeight: 600 }}>{i + 1}. {question.prompt}</legend>
                  {question.options.map((option: string, j: number) => (
                    <label key={j}>
                      <input type="radio" name={question.id} disabled={!mine || finished} checked={answers[question.id] === j}
                        onChange={() => setAnswers({ ...answers, [question.id]: j })} /> {option}
                    </label>
                  ))}
                </fieldset>
              ))}
              {mine && !finished && (
                <div className="form-actions">
                  <button className="primary always" disabled={busy || Object.keys(answers).length < questions.length}>Check my answers</button>
                </div>
              )}
              {data.attempts.length > 0 && <p className="muted small">Tries so far: {data.attempts.map((row: any) => `${row.score}%`).join(', ')}</p>}
            </form>
          ) : (
            <div className="stack">
              <h2 style={{ margin: 0 }}>{finished ? 'All done' : 'Nearly there'}</h2>
              <p className="muted">{finished ? 'You have finished this training.' : 'Mark every lesson as done to finish.'}</p>
            </div>
          )}
        </div>
      </div>
    </div>
  );
}
