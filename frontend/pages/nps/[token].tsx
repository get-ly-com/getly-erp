import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';

// Public page a customer contact opens from their private NPS link. No account needed: the link is the key,
// it shows only this one question, and it takes one answer per round. Answers go to CRM > Customer health.

type Survey = { company: string; question: string; first_name: string | null; open: boolean; answered: boolean };

const call = async (name: string, args: Record<string, unknown>) => {
  const { data, error } = await getSupabase().rpc(name, args);
  if (error) throw new Error(error.message || 'That didn’t work. Please try again.');
  return data;
};

export default function NpsSurvey() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [survey, setSurvey] = useState<Survey | null>(null);
  const [error, setError] = useState('');
  const [score, setScore] = useState<number | null>(null);
  const [comment, setComment] = useState('');
  const [sent, setSent] = useState(false);
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!token) return;
    call('nps_survey', { p_token: token }).then(setSurvey).catch((err) => setError(err.message));
  }, [token]);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (score === null) { setError('Choose a score from 0 to 10'); return; }
    run(async () => {
      try {
        setError('');
        await call('nps_submit', { p_token: token, p_score: score, p_comment: comment });
        setSent(true);
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <div className="auth" style={{ maxWidth: 640 }}>
      <Head><title>{survey ? `A quick question from ${survey.company}` : 'A quick question'}</title><meta name="robots" content="noindex" /></Head>
      {!survey && !error && <p className="muted">Loading…</p>}
      {!survey && error && <><h1>Link not working</h1><p className="error">{error}</p></>}
      {survey && (sent || survey.answered) && (
        <>
          <h1>Thank you</h1>
          <p>{sent ? `Your answer has gone to ${survey.company}.` : 'You have already answered this survey.'} We read every comment.</p>
        </>
      )}
      {survey && !sent && !survey.answered && !survey.open && (
        <><h1>This survey has closed</h1><p className="muted">Thank you for opening it. {survey.company} is no longer taking answers here.</p></>
      )}
      {survey && !sent && !survey.answered && survey.open && (
        <form onSubmit={submit} className="stack">
          <h1>{survey.first_name ? `Hi ${survey.first_name}` : 'Hello'}</h1>
          <p>{survey.question}</p>
          <fieldset style={{ border: 0, padding: 0, margin: 0 }}>
            <legend className="sr-only">Score from 0, not at all likely, to 10, extremely likely</legend>
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(11, minmax(0, 1fr))', gap: 4 }}>
              {Array.from({ length: 11 }, (_, n) => (
                <button key={n} type="button" aria-pressed={score === n} className={score === n ? 'primary' : undefined}
                  style={{ padding: '10px 0', minWidth: 0 }} onClick={() => setScore(n)}>{n}</button>
              ))}
            </div>
            <div className="muted small" style={{ display: 'flex', justifyContent: 'space-between', marginTop: 4 }}>
              <span>Not at all likely</span><span>Extremely likely</span>
            </div>
          </fieldset>
          <label>What is the main reason for your score? <span className="muted small">(optional)</span>
            <textarea rows={4} maxLength={2000} value={comment} onChange={(e) => setComment(e.target.value)} />
          </label>
          {error && <p className="error">{error}</p>}
          <button className="primary" disabled={busy || score === null}>{busy ? 'Sending…' : 'Send answer'}</button>
          <p className="muted small">Your answer goes only to {survey.company}. You can answer once.</p>
        </form>
      )}
    </div>
  );
}
