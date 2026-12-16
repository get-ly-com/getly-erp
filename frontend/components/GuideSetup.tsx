import { FormEvent, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Set-up side of the selling guide (migration 8261): the questions sellers ask, and the rules that say which
// items each answer points to and why. Owners and admins only; the database checks this too.

export type GuideRule = { id: string; answer: string; item_id: string; item: string | null; points: number; reason: string };
export type GuideQuestion = { id: string; position: number; question: string; answers: string[]; rules: GuideRule[] };
export type Guide = { can_edit: boolean; questions: GuideQuestion[]; items: { id: string; name: string; price: number | null }[] };

export default function GuideSetup({ guide, onChanged }: { guide: Guide; onChanged: () => void }) {
  const [question, setQuestion] = useState('');
  const [answers, setAnswers] = useState('');
  const { busy, run } = useSubmit();

  const addQuestion = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        await rpc('crm', 'guide_question_save', {
          p_id: null, p_question: question, p_answers: answers.split(',').map((a) => a.trim()).filter(Boolean),
          p_position: (guide.questions.length + 1) * 10
        });
        setQuestion(''); setAnswers('');
        toast.success('Question added');
        onChanged();
      } catch (err: any) { toast.error(err.message); }
    });
  };

  return (
    <div className="stack">
      <form className="card stack" onSubmit={addQuestion}>
        <h2>Add a question</h2>
        <label>Question<input value={question} maxLength={200} onChange={(e) => setQuestion(e.target.value)} placeholder="How many people will use it?" required /></label>
        <label>Answers, separated by commas<input value={answers} onChange={(e) => setAnswers(e.target.value)} placeholder="1 to 5, 6 to 20, More than 20" required /></label>
        <div><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Add question'}</button></div>
      </form>
      {guide.questions.map((q) => <QuestionCard key={q.id} q={q} items={guide.items} onChanged={onChanged} />)}
    </div>
  );
}

function QuestionCard({ q, items, onChanged }: { q: GuideQuestion; items: Guide['items']; onChanged: () => void }) {
  const [answer, setAnswer] = useState(q.answers[0] || '');
  const [item, setItem] = useState('');
  const [points, setPoints] = useState('10');
  const [reason, setReason] = useState('');
  const { busy, run } = useSubmit();

  const act = (fn: () => Promise<unknown>, done: string) => run(async () => {
    try { await fn(); toast.success(done); onChanged(); } catch (err: any) { toast.error(err.message); }
  });

  const addRule = (e: FormEvent) => {
    e.preventDefault();
    return act(async () => {
      await rpc('crm', 'guide_rule_save', { p_question: q.id, p_answer: answer, p_item: item, p_points: Number(points), p_reason: reason });
      setReason('');
    }, 'Rule saved');
  };

  const removeQuestion = async () => {
    if (!(await confirmDialog(`Delete “${q.question}” and its ${q.rules.length} rule${q.rules.length === 1 ? '' : 's'}?`))) return;
    act(() => rpc('crm', 'guide_question_delete', { p_id: q.id }), 'Question deleted');
  };

  return (
    <div className="card stack">
      <div className="row" style={{ justifyContent: 'space-between', gap: 8 }}>
        <div><h3 style={{ margin: 0 }}>{q.question}</h3><p className="muted small">Answers: {q.answers.join(' · ')}</p></div>
        <button className="danger" disabled={busy} onClick={removeQuestion}>Delete question</button>
      </div>
      {q.rules.length === 0 ? <p className="muted">No rules yet. Add one below so this question points to items.</p> : (
        <div className="table-wrap"><table>
          <thead><tr><th>When the answer is</th><th>Item</th><th className="num">Points</th><th>Why</th><th /></tr></thead>
          <tbody>{q.rules.map((r) => (
            <tr key={r.id}>
              <td>{r.answer}</td>
              <td>{r.item || 'Item removed'}</td>
              <td className={`num${r.points < 0 ? ' text-danger' : ''}`}>{r.points > 0 ? '+' : ''}{r.points}</td>
              <td className="wrap">{r.reason}</td>
              <td><button disabled={busy} aria-label={`Remove rule for ${r.item || 'item'}`}
                onClick={() => act(() => rpc('crm', 'guide_rule_delete', { p_id: r.id }), 'Rule removed')}>Remove</button></td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
      <form className="row" style={{ gap: 8, flexWrap: 'wrap', alignItems: 'end' }} onSubmit={addRule}>
        <label>When the answer is
          <select value={answer} onChange={(e) => setAnswer(e.target.value)}>{q.answers.map((a) => <option key={a} value={a}>{a}</option>)}</select>
        </label>
        <label>Item
          <select value={item} onChange={(e) => setItem(e.target.value)} required>
            <option value="">Choose an item</option>
            {items.map((i) => <option key={i.id} value={i.id}>{i.name}</option>)}
          </select>
        </label>
        <label>Points (minus to push it away)
          <input type="number" min={-100} max={100} value={points} onChange={(e) => setPoints(e.target.value)} style={{ width: 90 }} required />
        </label>
        <label>Why (shown to the seller)
          <input value={reason} maxLength={200} onChange={(e) => setReason(e.target.value)} placeholder="Covers up to 20 users" required />
        </label>
        <button className="primary" disabled={busy}>Add rule</button>
      </form>
    </div>
  );
}
