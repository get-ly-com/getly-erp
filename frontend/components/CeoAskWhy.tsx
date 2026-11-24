import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Ask why (migration 950). Rules say what moved a number; only people know why in business terms
// (a lost contract, a price change, a late entry). The owner sends one cause to one team member, they answer with a
// reason type and a sentence, and the answers sit next to the rule explanation and add up to a record of reasons.

export type WhyQuestion = {
  id: string; metric: string; cause: string | null; question: string; status: 'open' | 'answered';
  asked_by: string | null; assigned_to: string | null; assigned_id: string; reason_type: string | null; reason: string | null;
  answer: string | null; answered_by: string | null; answered_at: string | null; created_at: string; mine: boolean;
};
type WhyList = { can_ask: boolean; questions: WhyQuestion[]; reasons: { reason_type: string; reason: string; count: number }[] };
type Person = { id: string; name: string | null; role: string };

export const REASONS: [string, string][] = [
  ['lost_customer', 'Lost or smaller customer'], ['new_customer', 'New or bigger customer'], ['price_change', 'Price change'],
  ['volume_change', 'More or fewer orders'], ['one_off', 'One-off'], ['timing', 'Timing (booked early or late)'],
  ['seasonal', 'Seasonal'], ['staffing', 'Staffing'], ['supplier_cost', 'Supplier cost'], ['data_error', 'Data entry error'], ['other', 'Other']
];

const METRIC: Record<string, string> = {
  cash_runway_months: 'Cash runway', net_margin_pct: 'Net margin', revenue_growth_pct: 'Sales growth',
  ar_overdue_pct: 'Overdue receivables', dso_days: 'Days to get paid', top_customer_share_pct: 'Biggest customer share'
};
const day = (iso: string) => new Date(iso).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });

function Answered({ q }: { q: WhyQuestion }) {
  return (
    <li style={{ display: 'grid', gap: 2 }}>
      <span><span className="badge done">{q.reason}</span> <b>{q.answer}</b></span>
      <span className="muted small">{q.cause || q.question} · {q.answered_by}{q.answered_at ? `, ${day(q.answered_at)}` : ''}</span>
    </li>
  );
}

// Answer form, shared by the CEO view and the "Questions for you" page
export function AnswerForm({ q, onDone }: { q: WhyQuestion; onDone: () => void }) {
  const [reason, setReason] = useState('');
  const [answer, setAnswer] = useState('');
  const busy = useSubmit();
  const send = () => busy.run(async () => {
    try {
      await rpc('analytics', 'ceo_answer_why', { p_id: q.id, p_reason_type: reason, p_answer: answer });
      toast.success('Answer saved');
      onDone();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  return (
    <div className="stack" style={{ gap: 8 }}>
      <div className="form-grid">
        <label>Main reason
          <select value={reason} onChange={(e) => setReason(e.target.value)}>
            <option value="">Pick one</option>
            {REASONS.map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
      </div>
      <label>What happened
        <textarea value={answer} maxLength={2000} onChange={(e) => setAnswer(e.target.value)} placeholder="For example: Al Noor moved their monthly order to a competitor in October." />
      </label>
      <div><button type="button" className="btn small" disabled={!reason || answer.trim().length < 3 || busy.busy} onClick={send}>{busy.busy ? 'Saving…' : 'Save answer'}</button></div>
    </div>
  );
}

// Inside the Why? drawer: what people already said about this measure, and a form to ask someone
export function AskWhy({ metric, causes }: { metric: string; causes: string[] }) {
  const [data, setData] = useState<WhyList | null>(null);
  const [people, setPeople] = useState<Person[]>([]);
  const [cause, setCause] = useState('');
  const [who, setWho] = useState('');
  const [question, setQuestion] = useState('');
  const busy = useSubmit();

  const load = useCallback(() => rpc<WhyList>('analytics', 'ceo_why_questions', { p_metric: metric }).then(setData).catch(() => setData(null)), [metric]);
  useEffect(() => { load(); }, [load]);
  useEffect(() => { if (data?.can_ask) rpc<Person[]>('analytics', 'ceo_why_people').then(setPeople).catch(() => setPeople([])); }, [data?.can_ask]);
  useEffect(() => { const c0 = causes[0] || ''; setCause(c0); setQuestion(c0 ? `${c0} Why did this happen?` : ''); }, [causes]);

  const pickCause = (c0: string) => { setCause(c0); setQuestion(c0 ? `${c0} Why did this happen?` : ''); };
  const send = () => busy.run(async () => {
    try {
      await rpc('analytics', 'ceo_ask_why', { p_metric: metric, p_assignee: who, p_question: question, p_cause: cause || null });
      toast.success('Question sent', { detail: 'They get a notification and answer from Questions for you.' });
      setWho('');
      load();
    } catch (err: any) { toast.error('Not sent', { detail: err.message }); }
  });

  if (!data) return null;
  const answered = data.questions.filter((q) => q.status === 'answered');
  const open = data.questions.filter((q) => q.status === 'open');
  return (
    <div className="card stack" style={{ gap: 12 }}>
      <div>
        <span className="stat-label">What your team said</span>
        <p className="muted small">The rules above show what moved. Ask the person closest to it why, in business terms.</p>
      </div>
      {answered.length > 0 && <ul className="stack" style={{ gap: 8, paddingLeft: 0, listStyle: 'none' }}>{answered.map((q) => <Answered key={q.id} q={q} />)}</ul>}
      {open.length > 0 && (
        <ul className="stack" style={{ gap: 6, paddingLeft: 0, listStyle: 'none' }}>
          {open.map((q) => <li key={q.id} className="small"><span className="badge pending">Waiting</span> {q.assigned_to}: {q.question}</li>)}
        </ul>
      )}
      {!answered.length && !open.length && <p className="muted small">No answers recorded for this number yet.</p>}
      {data.can_ask && (
        <div className="stack" style={{ gap: 8 }}>
          <div className="form-grid">
            {causes.length > 0 && (
              <label>About
                <select value={cause} onChange={(e) => pickCause(e.target.value)}>
                  {causes.map((c0) => <option key={c0} value={c0}>{c0.length > 70 ? `${c0.slice(0, 70)}…` : c0}</option>)}
                  <option value="">Something else</option>
                </select>
              </label>
            )}
            <label>Ask
              <select value={who} onChange={(e) => setWho(e.target.value)}>
                <option value="">Pick a person</option>
                {people.map((p) => <option key={p.id} value={p.id}>{p.name || 'Unnamed'} ({p.role})</option>)}
              </select>
            </label>
          </div>
          <label>Question
            <textarea value={question} maxLength={1000} onChange={(e) => setQuestion(e.target.value)} placeholder="What do you want to know?" />
          </label>
          <div><button type="button" className="btn small" disabled={!who || question.trim().length < 5 || busy.busy} onClick={send}>{busy.busy ? 'Sending…' : 'Send question'}</button></div>
        </div>
      )}
    </div>
  );
}

// CEO view card: every question and answer, with the 12-month tally of reasons
export function WhyAnswers() {
  const [data, setData] = useState<WhyList | null>(null);
  const [answering, setAnswering] = useState<string | null>(null);
  const busy = useSubmit();
  const load = useCallback(() => rpc<WhyList>('analytics', 'ceo_why_questions').then(setData).catch(() => setData(null)), []);
  useEffect(() => { load(); }, [load]);
  if (!data || !data.questions.length) return null;
  const open = data.questions.filter((q) => q.status === 'open');
  const withdraw = (q: WhyQuestion) => busy.run(async () => {
    try { await rpc('analytics', 'ceo_why_dismiss', { p_id: q.id }); toast.success('Question withdrawn'); load(); }
    catch (err: any) { toast.error('Not withdrawn', { detail: err.message }); }
  });
  return (
    <Card title="Why numbers moved, in your team's words"
      aside={<span className="muted small">{open.length ? `${open.length} waiting for an answer` : 'All answered'}</span>}>
      {data.reasons.length > 0 && (
        <p className="small" style={{ marginBottom: 12 }}>
          Last 12 months: {data.reasons.map((r) => `${r.reason} ${r.count}`).join(' · ')}
          {data.reasons.some((r) => r.reason_type === 'data_error') && <> · <Link href="/dashboard/accounting/ledger">Data errors are fixed in the ledger</Link></>}
        </p>
      )}
      <ul className="stack" style={{ gap: 10, paddingLeft: 0, listStyle: 'none' }}>
        {data.questions.slice(0, 12).map((q) => (
          <li key={q.id} style={{ display: 'grid', gap: 4 }}>
            <span className="small"><b>{METRIC[q.metric] || q.metric}</b> · {q.question}</span>
            {q.status === 'answered'
              ? <span><span className="badge done">{q.reason}</span> {q.answer} <span className="muted small">({q.answered_by})</span></span>
              : (
                <span className="small" style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
                  <span className="badge pending">Waiting</span> Asked {q.assigned_to} on {day(q.created_at)}
                  {q.mine && answering !== q.id && <button type="button" className="btn ghost small" onClick={() => setAnswering(q.id)}>Answer</button>}
                  {data.can_ask && <button type="button" className="btn ghost small" disabled={busy.busy} onClick={() => withdraw(q)}>Withdraw</button>}
                </span>
              )}
            {answering === q.id && <AnswerForm q={q} onDone={() => { setAnswering(null); load(); }} />}
          </li>
        ))}
      </ul>
    </Card>
  );
}

// "Questions for you": for anyone in the company, not only CEO-view roles
export function MyWhyQuestions() {
  const [items, setItems] = useState<WhyQuestion[] | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(() => rpc<WhyQuestion[]>('analytics', 'my_why_questions').then(setItems).catch((err) => setError(err.message)), []);
  useEffect(() => { load(); }, [load]);
  if (error) return <p className="muted">{error}</p>;
  if (!items) return <p className="muted">Loading…</p>;
  if (!items.length) return <div className="card"><p className="muted">Nobody has asked you anything yet. When the owner wants to know why a number moved, the question shows up here.</p></div>;
  return (
    <div className="stack">
      {items.map((q) => (
        <article key={q.id} className="card stack" style={{ gap: 8 }}>
          <span className="muted small">{q.asked_by} asked on {day(q.created_at)} about {METRIC[q.metric] || q.metric}</span>
          <h3 style={{ margin: 0 }}>{q.question}</h3>
          {q.status === 'answered'
            ? <p><span className="badge done">{q.reason}</span> {q.answer}</p>
            : <AnswerForm q={q} onDone={load} />}
        </article>
      ))}
    </div>
  );
}
