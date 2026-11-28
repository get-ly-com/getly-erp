// Quiz results by question (migration 1599): how people did on a course quiz, counted from their tries.
// Rules only, no AI. Hides itself when the function is missing or errors, so the page is unchanged until then.
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

export type QuestionResult = {
  id: string;
  answered: number;
  right: number;
  right_pct: number | null;
  first_answered: number;
  first_right_pct: number | null;
  common_wrong: { option: number; text: string | null; times: number } | null;
};

export type QuizResultsData = {
  attempts: number;
  people: number;
  passed: number;
  first_try_pass: number;
  avg_tries_to_pass: number | null;
  avg_first_score: number | null;
  questions: QuestionResult[];
};

// Null until loaded, and stays null if the call fails.
export function useQuizResults(courseId: string | undefined, reloadKey: unknown) {
  const [data, setData] = useState<QuizResultsData | null>(null);
  useEffect(() => {
    if (!courseId) return;
    let live = true;
    rpc('learning', 'quiz_results', { p_course: courseId })
      .then((result: QuizResultsData) => { if (live) setData(result); })
      .catch(() => { if (live) setData(null); });
    return () => { live = false; };
  }, [courseId, reloadKey]);
  return data;
}

// A question is flagged when at least 3 answers came in and fewer than half were right.
export const oftenMissed = (row?: QuestionResult) => !!row && row.answered >= 3 && row.right_pct !== null && row.right_pct < 50;

export function QuizSummary({ data }: { data: QuizResultsData | null }) {
  if (!data || data.attempts === 0) return null;
  const firstPct = data.people ? Math.round((100 * data.first_try_pass) / data.people) : null;
  const missed = data.questions.filter((row) => oftenMissed(row)).length;
  return (
    <div className="stack">
      <div className="stats">
        <div className="card"><div className="stat-label">People who tried the quiz</div><div className="stat-value">{data.people}</div></div>
        <div className="card"><div className="stat-label">Passed first time</div><div className="stat-value">{firstPct === null ? '—' : `${firstPct}%`}</div>
          <div className="muted small">{data.first_try_pass} of {data.people}</div></div>
        <div className="card"><div className="stat-label">Tries to pass, on average</div><div className="stat-value">{data.avg_tries_to_pass ?? '—'}</div>
          <div className="muted small">{data.passed} passed so far</div></div>
        <div className="card"><div className="stat-label">Average first score</div><div className="stat-value">{data.avg_first_score === null ? '—' : `${data.avg_first_score}%`}</div></div>
      </div>
      {missed > 0 && (
        <p className="notice" role="status">
          {missed === 1 ? '1 question is' : `${missed} questions are`} answered wrong more often than right. Check the lessons cover it, or reword the question.
        </p>
      )}
    </div>
  );
}

export function QuestionResultLine({ row }: { row?: QuestionResult }) {
  if (!row || row.answered === 0) return null;
  return (
    <div className="muted small">
      {oftenMissed(row) && <span className="badge overdue" style={{ marginRight: 8 }}>Often missed</span>}
      Right {row.right} of {row.answered} times ({row.right_pct}%)
      {row.first_right_pct !== null && row.first_answered > 0 && <>, {row.first_right_pct}% on the first try</>}
      {row.common_wrong && <>. Most picked wrong answer: “{row.common_wrong.text ?? `option ${row.common_wrong.option + 1}`}” ({row.common_wrong.times})</>}
    </div>
  );
}

export function QuizResultsNote({ data }: { data: QuizResultsData | null }) {
  if (!data || data.attempts === 0) return null;
  return <p className="muted small" style={{ margin: 0 }}>Counted from every quiz try ({data.attempts}). If you change a question’s right answer, older tries are checked against the new one.</p>;
}
