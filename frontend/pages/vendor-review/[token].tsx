import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { formatDate } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';

// Public page a supplier opens from a private link to answer a security questionnaire. No account needed:
// the link is the key, and it only shows this one questionnaire. The answers go to the buyer's
// Governance > Supplier security reviews page, where they are checked and scored.

type Question = { id: string; section: string; question: string; guidance: string; answer: string | null; comment: string };
type Review = {
  company: string; supplier: string; title: string; message: string | null; due_on: string | null; status: string; open: boolean;
  respondent: string; submitted_at: string | null; questions: Question[];
};

const SECTION: Record<string, string> = {
  access_control: 'Access control', encryption: 'Encryption', incident_response: 'Incident response', backups: 'Backups and continuity',
  subprocessors: 'Subprocessors', certifications: 'Certifications and testing', other: 'Other'
};
const ANSWERS: [string, string][] = [['yes', 'Yes'], ['partial', 'Partly'], ['no', 'No'], ['na', 'Not applicable']];

const call = async (name: string, args: Record<string, unknown>) => {
  const { data, error } = await getSupabase().rpc(name, args);
  if (error) throw new Error(error.message || 'That didn’t work. Please try again.');
  return data;
};

export default function VendorReview() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [review, setReview] = useState<Review | null>(null);
  const [error, setError] = useState('');
  const [sent, setSent] = useState(false);
  const [answers, setAnswers] = useState<Record<string, { answer: string; comment: string }>>({});
  const [respondent, setRespondent] = useState('');
  const [saved, setSaved] = useState(false);
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!token) return;
    call('vendor_review', { p_token: token })
      .then((data: Review) => {
        setReview(data);
        setAnswers(Object.fromEntries(data.questions.map((q) => [q.id, { answer: q.answer || '', comment: q.comment || '' }])));
        setRespondent(data.respondent || '');
      })
      .catch((err) => setError(err.message));
  }, [token]);

  const set = (id: string, key: 'answer' | 'comment', value: string) => { setSaved(false); setAnswers((a) => ({ ...a, [id]: { ...a[id], [key]: value } })); };
  const missing = review ? review.questions.filter((q) => !answers[q.id]?.answer).length : 0;

  const send = (final: boolean) => run(async () => {
    try {
      setError('');
      await call('vendor_review_submit', { p_token: token, p_data: {
        final, respondent, answers: review!.questions.map((q) => ({ id: q.id, answer: answers[q.id]?.answer || null, comment: answers[q.id]?.comment || '' }))
      } });
      if (final) setSent(true);
      else setSaved(true);
    } catch (err: any) { setError(err.message); }
  });
  const submit = (event: FormEvent) => { event.preventDefault(); send(true); };

  const sections = review ? Array.from(new Set(review.questions.map((q) => q.section))) : [];

  return (
    <div className="auth" style={{ maxWidth: 720 }}>
      <Head><title>Security questionnaire{review ? ` for ${review.company}` : ''}</title><meta name="robots" content="noindex" /></Head>
      {!review && !error && <p className="muted">Loading…</p>}
      {!review && error && <><h1>Link not working</h1><p className="error">{error}</p></>}
      {review && sent && (
        <>
          <h1>Thank you</h1>
          <p>Your answers have gone to {review.company}. You can open this link again to change them until they have been reviewed.</p>
        </>
      )}
      {review && !sent && (
        <>
          <h1>{review.title}</h1>
          <p className="muted">
            {review.company} asks {review.supplier} to answer these security questions{review.due_on ? ` by ${formatDate(review.due_on)}` : ''}.
            Answer for the service you provide to {review.company}. Add a comment where an answer needs context, and say what evidence you can share, such as a SOC 2 report or ISO 27001 certificate.
          </p>
          {review.message && <blockquote style={{ whiteSpace: 'pre-wrap', margin: '8px 0', paddingLeft: 12, borderLeft: '3px solid var(--border, #ddd)' }}>{review.message}</blockquote>}
          {review.status === 'submitted' && <p className="notice">You sent your answers{review.submitted_at ? ` on ${formatDate(review.submitted_at)}` : ''}. You can still change them until {review.company} reviews them.</p>}
          {review.status === 'completed' && <p className="notice">{review.company} has reviewed your answers. Thank you.</p>}

          {review.open ? (
            <form onSubmit={submit}>
              {sections.map((sec) => (
                <fieldset key={sec} style={{ border: 0, padding: 0, margin: '12px 0' }}>
                  <legend><h2 style={{ fontSize: '1.1rem', margin: '8px 0' }}>{SECTION[sec] || sec}</h2></legend>
                  {review.questions.filter((q) => q.section === sec).map((q) => (
                    <div key={q.id} style={{ display: 'grid', gap: 6, marginBottom: 16 }}>
                      <strong style={{ fontWeight: 500 }}>{review.questions.indexOf(q) + 1}. {q.question}</strong>
                      {q.guidance && <span className="muted small">{q.guidance}</span>}
                      <div role="radiogroup" aria-label={q.question} style={{ display: 'flex', flexWrap: 'wrap', gap: 12 }}>
                        {ANSWERS.map(([value, label]) => (
                          <label key={value} style={{ display: 'inline-flex', gap: 6, alignItems: 'center', fontWeight: 400 }}>
                            <input type="radio" name={`q-${q.id}`} value={value} checked={answers[q.id]?.answer === value} onChange={() => set(q.id, 'answer', value)} /> {label}
                          </label>
                        ))}
                      </div>
                      <label className="small">Comment (optional)
                        <input maxLength={2000} value={answers[q.id]?.comment || ''} onChange={(e) => set(q.id, 'comment', e.target.value)} />
                      </label>
                    </div>
                  ))}
                </fieldset>
              ))}
              <label>Your name and role
                <input required maxLength={160} value={respondent} onChange={(e) => setRespondent(e.target.value)} placeholder="For example: Sam Lee, Head of Security" />
              </label>
              {missing > 0 && <p className="muted small">{missing} {missing === 1 ? 'question has' : 'questions have'} no answer yet.</p>}
              {error && <p className="error">{error}</p>}
              {saved && !error && <p className="muted small" role="status">Saved. Open this link again to finish.</p>}
              <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
                <button type="button" disabled={busy} onClick={() => send(false)}>Save and finish later</button>
                <button className="primary" disabled={busy || missing > 0}>{review.status === 'submitted' ? 'Send changes' : 'Send answers'}</button>
              </div>
            </form>
          ) : review.status !== 'completed' && <p className="muted">This questionnaire is closed.</p>}
        </>
      )}
    </div>
  );
}
