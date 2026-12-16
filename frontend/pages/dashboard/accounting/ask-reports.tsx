import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import k from '@/styles/accounting.module.css';
import AccountingNav from '@/components/AccountingNav';
import { BarChart, PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function AskReports() {
  return <AppShell><AskReportsApp /></AppShell>;
}

type Row = { label: string; amount: number };
type Answer = { question: string; measure: string; group: string; from: string; to: string; currency: string; balance: boolean;
  filter_word: string | null; why: string[]; rows: Row[]; total: number | null };
type Saved = { id: string; title: string; question: string; created_at: string; mine: boolean };

const EXAMPLES = [
  'sales by month this year',
  'spend on rent last year',
  'profit by cost centre last quarter',
  'top 10 expenses by account last 6 months',
  'cash by month last 12 months',
  'what customers owe us',
];

function AskReportsApp() {
  const [question, setQuestion] = useState('');
  const [answer, setAnswer] = useState<Answer | null>(null);
  const [saved, setSaved] = useState<Saved[] | null>(null);
  const [title, setTitle] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const loadSaved = async () => {
    try {
      setSaved(await rpc<Saved[]>('accounting', 'fr_list_questions'));
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => { loadSaved(); }, []);

  const ask = (text: string) => run(async () => {
    setQuestion(text);
    try {
      const result = await rpc<Answer>('accounting', 'fr_ask', { p_question: text });
      setAnswer(result);
      setTitle(text.slice(0, 120));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (question.trim().length < 3) {
      setError('Type a question, for example: sales by month this year');
      return;
    }
    return ask(question.trim());
  };

  const save = () => run(async () => {
    if (!answer) return;
    try {
      await rpc('accounting', 'fr_save_question', { p_title: title.trim() || answer.question, p_question: answer.question });
      toast.success('Report saved');
      await loadSaved();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const remove = (s: Saved) => run(async () => {
    if (!(await confirmDialog(`Delete the saved report ${s.title}?`))) return;
    try {
      await rpc('accounting', 'fr_delete_question', { p_id: s.id });
      toast.success('Saved report deleted');
      await loadSaved();
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Ask for a report" line="Type what you want to see in everyday words. ErpJoy shows how it read your question, so you can reword it if it guessed wrong." />

      <ErrorNotice message={error} />

      <form className="card" onSubmit={submit}>
        <div className="form-grid">
          <label>Your question
            <input maxLength={300} placeholder="spend on rent by month last year" value={question} onChange={(e) => setQuestion(e.target.value)} />
          </label>
        </div>
        <div className="form-actions">
          <button className="primary" disabled={busy}>Show me</button>
        </div>
        <p className="muted">Try:{' '}
          {EXAMPLES.map((ex) => (
            <button key={ex} type="button" className="ghost small" onClick={() => ask(ex)}>{ex}</button>
          ))}
        </p>
      </form>

      {busy && !answer && <SkeletonTable rows={4} columns={2} />}

      {answer && (
        <div className="card table-wrap" aria-live="polite">
          <h2>{answer.measure}{answer.filter_word ? `: ${answer.filter_word}` : ''}</h2>
          <p className="muted">{formatDate(answer.from)} to {formatDate(answer.to)}. Figures in {answer.currency}.</p>
          <details>
            <summary>Why these figures? How your question was read</summary>
            <ul>{answer.why.map((w) => <li key={w}>{w}</li>)}</ul>
          </details>
          {answer.rows.length === 0 ? (
            <EmptyState icon="item" title="Nothing found" line="No ledger entries match. Try a longer period or a different word." />
          ) : (
            <>
              {answer.group === 'month' && answer.rows.length > 1 && (
                <BarChart data={answer.rows.map((r) => ({ label: r.label, value: Number(r.amount) }))} format={(n: number) => money(n)} />
              )}
              <table className={k.collapse}>
                <thead><tr><th>{answer.group === 'month' ? 'Month' : answer.group === 'account' ? 'Account' : answer.group === 'cost_center' ? 'Cost centre' : 'What'}</th><th className="num">Amount</th></tr></thead>
                <tbody>
                  {answer.rows.map((r) => <tr key={r.label}><td>{r.label}</td><td className="num">{money(r.amount)}</td></tr>)}
                  {answer.total !== null && answer.rows.length > 1 && (
                    <tr><td><strong>Total</strong></td><td className="num"><strong>{money(answer.total)}</strong></td></tr>
                  )}
                </tbody>
              </table>
              {answer.balance && answer.group === 'month' && <p className="muted">These are month-end balances, so there is no total.</p>}
            </>
          )}
          <div className="form-grid">
            <label>Save as<input maxLength={120} value={title} onChange={(e) => setTitle(e.target.value)} /></label>
          </div>
          <div className="form-actions">
            <button type="button" className="ghost" disabled={busy} onClick={save}>Save this report</button>
          </div>
        </div>
      )}

      <div className="card">
        <h2>Saved reports</h2>
        {!saved ? <SkeletonTable rows={3} columns={2} /> : saved.length === 0 ? (
          <EmptyState icon="item" title="No saved reports yet" line="Ask a question, then save it here to run again any time with fresh figures." />
        ) : (
          <table className={k.collapse}>
            <thead><tr><th>Name</th><th className={k.lo}>Question</th><th /></tr></thead>
            <tbody>
              {saved.map((s) => (
                <tr key={s.id}>
                  <td><strong>{s.title}</strong></td>
                  <td className={`muted ${k.lo}`}>{s.question}</td>
                  <td className="num">
                    <button type="button" className="ghost small" aria-label={`Run ${s.title}`} onClick={() => ask(s.question)}>Run</button>
                    <button type="button" className="ghost small danger" aria-label={`Delete ${s.title}`} onClick={() => remove(s)}>Delete</button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
