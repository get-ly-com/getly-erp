import Link from 'next/link';
import { FormEvent, KeyboardEvent, useEffect, useRef, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { QUESTIONS, Result, SUGGESTIONS } from '@/lib/askCatalogue';
import { intelligence } from '@/lib/intelligence';
import useSubmit from '@/lib/useSubmit';
import p from '@/styles/planning.module.css';

// "Ask your business": answers from the company's own data, with the rows behind every answer.
// The question picks one of a fixed set of safe questions (planning.ask); nothing else runs.

type Reply = { answer: string; worded?: 'model' | 'template'; result: Result | null; ai: 'on' | 'off' | 'demo'; model: string | null };
type Turn = { question: string; reply: Reply };

const MAX = 500;

const cell = (value: any, kind: string | undefined, currency: string) => {
  if (value === null || value === undefined || value === '') return '-';
  if (kind === 'money') return new Intl.NumberFormat(undefined, { style: 'currency', currency, maximumFractionDigits: 0 }).format(Number(value));
  if (kind === 'number') return Number(value).toLocaleString();
  if (kind === 'percent') return `${value}%`;
  if (kind === 'date') return new Date(`${String(value).slice(0, 10)}T00:00:00`).toLocaleDateString();
  return String(value);
};

export default function BrainAsk() {
  const [question, setQuestion] = useState('');
  const [turns, setTurns] = useState<Turn[]>([]);
  const [pending, setPending] = useState('');
  const [error, setError] = useState('');
  const [ai, setAi] = useState<Reply['ai'] | null>(null);
  const [failed, setFailed] = useState<{ text: string; key?: string } | null>(null);
  const { busy, run } = useSubmit();
  const end = useRef<HTMLDivElement>(null);

  useEffect(() => { end.current?.scrollIntoView({ block: 'nearest', behavior: 'smooth' }); }, [turns.length, pending]);

  const ask = (text: string, key?: string) => run(async () => {
    setError('');
    setFailed(null);
    setPending(text);
    try {
      const reply = await intelligence<Reply>('ask', key ? { key, question: text } : { question: text });
      setTurns((list) => [...list, { question: text, reply }]);
      setAi(reply.ai);
      if (text === question.trim()) setQuestion('');
    } catch (err: any) {
      setError(err.message);
      setFailed({ text, key });
    } finally {
      setPending('');
    }
  });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    const text = question.trim();
    if (!text) return setError('Type a question first');
    ask(text);
  };

  const onKey = (event: KeyboardEvent<HTMLTextAreaElement>) => {
    if (event.key === 'Enter' && !event.shiftKey && !event.nativeEvent.isComposing) {
      event.preventDefault();
      event.currentTarget.form?.requestSubmit();
    }
  };

  const aiLine = ai === 'on' ? 'AI picks the question and words the answer'
    : ai === 'demo' ? 'The demo doesn’t call AI: your question is matched by keywords'
      : ai === 'off' ? 'AI not connected: your question is matched by keywords' : 'Answers come from your own books';

  return (
    <section className={`card ${p.ask}`} aria-labelledby="business-ask-title">
      <div className={p.askHead}>
        <span className={p.spark} aria-hidden="true"><Icon name="assistant" size={18} /></span>
        <div style={{ flex: 1 }}>
          <h2 id="business-ask-title">Ask your business</h2>
          <p className="muted">Answers come only from your company’s own records, and show the rows they came from.</p>
        </div>
        <span className={`${p.aiState} ${ai === 'on' ? p.on : ''}`} title={aiLine}><i aria-hidden="true" />{ai === 'on' ? 'AI on' : ai ? 'AI off' : ''}</span>
      </div>

      {(turns.length > 0 || pending) && (
        <div className={p.thread} aria-live="polite">
          {turns.map((t, n) => <TurnView key={n} turn={t} />)}
          {pending && (
            <>
              <div className={p.question}>{pending}</div>
              <div className={p.answer} role="status" aria-label="Looking it up">
                <Skeleton width="85%" height={11} /><Skeleton width="60%" height={11} />
              </div>
            </>
          )}
          <div ref={end} />
        </div>
      )}

      {turns.length === 0 && !pending && (
        <div className={p.suggestions}>
          {SUGGESTIONS.map((text) => (
            <button key={text} type="button" className={`${p.suggestion} always small`} disabled={busy} onClick={() => ask(text)}>{text}</button>
          ))}
        </div>
      )}

      <form onSubmit={submit} className={p.composer}>
        <label className="sr-only" htmlFor="business-ask">Your question</label>
        <textarea id="business-ask" rows={2} maxLength={MAX} value={question} onChange={(e) => setQuestion(e.target.value)} onKeyDown={onKey}
          placeholder="Ask anything, like: who owes us the most?" />
        <div className={p.composerFoot}>
          <span className="muted small">{aiLine}</span>
          <button className="primary small always" disabled={busy} aria-busy={busy}>{busy ? 'Looking…' : 'Ask'}<Icon name="arrow-right" size={14} /></button>
        </div>
        <ErrorNotice message={error} onRetry={failed ? () => ask(failed.text, failed.key) : undefined} />
        <details>
          <summary className="small muted">Questions it can answer</summary>
          <div className={p.suggestions} style={{ padding: '8px 0 0' }}>
            {QUESTIONS.map((q) => (
              <button key={q.key} type="button" className={`${p.suggestion} always small ghost`} disabled={busy} onClick={() => ask(q.title, q.key)}>{q.title}</button>
            ))}
          </div>
        </details>
      </form>
    </section>
  );
}

function TurnView({ turn }: { turn: Turn }) {
  const [rows, setRows] = useState(false);
  const r = turn.reply.result;
  return (
    <>
      <div className={p.question}>{turn.question}</div>
      <div className={p.answer}>
        <p>{turn.reply.answer}</p>
        {r && (
          <>
            <div className={p.answerFoot}>
              <span><Icon name="info" size={12} /> {r.title}{r.params?.from && !['overdue_invoices', 'bills_due', 'cash_runway', 'stock_to_reorder', 'pipeline_by_stage'].includes(r.question)
                ? `, ${new Date(`${r.params.from}T00:00:00`).toLocaleDateString()} to ${new Date(`${r.params.to}T00:00:00`).toLocaleDateString()}` : ''}</span>
              <span>Source: {r.source}</span>
              <button type="button" className="link small always" aria-expanded={rows} onClick={() => setRows((v) => !v)}>{rows ? 'Hide' : 'Show'} the {r.rows.length} {r.rows.length === 1 ? 'row' : 'rows'}</button>
              {r.link && <Link href={r.link} className="small">Open in Get-ly</Link>}
            </div>
            {rows && (
              <div className={p.sourceTable}>
                {r.rows.length === 0 ? <p className="muted small" style={{ padding: 10, margin: 0 }}>No rows.</p> : (
                  <table>
                    <thead><tr>{r.columns.map((c) => <th key={c.key} className={c.kind === 'money' || c.kind === 'number' ? 'num' : ''}>{c.label}</th>)}</tr></thead>
                    <tbody>
                      {r.rows.map((row, i) => (
                        <tr key={i}>{r.columns.map((c) => <td key={c.key} className={c.kind === 'money' || c.kind === 'number' ? 'num' : ''}>{cell(row[c.key], c.kind, r.base)}</td>)}</tr>
                      ))}
                    </tbody>
                  </table>
                )}
              </div>
            )}
            <small className="muted">{turn.reply.worded === 'model' ? 'Worded by AI from these rows only. Check anything important before acting on it.' : 'Worked out from these rows.'}</small>
          </>
        )}
      </div>
    </>
  );
}
