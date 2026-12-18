import { FormEvent, useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import Segmented from '@/components/ui/Segmented';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { formatDate } from '@/lib/api';
import { count } from '@/lib/format';
import useSubmit from '@/lib/useSubmit';

// Shop > Reviews > Questions (6971): shoppers ask on a product page, the team answers here.
// Only questions with an answer that the team publishes show on the shop.

type Status = 'pending' | 'published' | 'hidden';
type Question = {
  id: string; item_id: string; product: string; question: string; asker_name: string | null; email: string | null;
  status: Status; answer: string | null; answered_at: string | null; created_at: string;
};
type Data = { counts: Record<Status, number>; questions: Question[] };

const STATUS: Record<Status, [string, string]> = { pending: ['pending', 'Needs an answer'], published: ['paid', 'On the shop'], hidden: ['void', 'Hidden'] };
const MAX_ANSWER = 1500;

export default function ProductQuestionsAdmin({ canEdit, onPending }: { canEdit: boolean; onPending?: (n: number) => void }) {
  const [data, setData] = useState<Data | null>(null);
  const [filter, setFilter] = useState<string>('pending');
  const [error, setError] = useState('');
  const [answering, setAnswering] = useState<Question | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Data>('commerce', 'list_questions', { p_status: filter || null });
      setData(d);
      onPending?.(d.counts.pending);
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [filter, onPending]);
  useEffect(() => { load(); }, [load]);

  const save = (q: Question, status: Status, answer?: string) => run(async () => {
    try {
      await rpc('commerce', 'answer_question', { p_id: q.id, p_status: status, p_answer: answer ?? null });
      toast.success(status === 'published' ? 'Answer is on the shop' : status === 'hidden' ? 'Question hidden' : 'Answer saved');
      setAnswering(null);
      await load();
    } catch (err: any) { toast.error(err.message); }
  });

  return (
    <section className="card" id="questions">
      <div className="page-head">
        <div>
          <h2>Questions from shoppers</h2>
          <p className="muted small" style={{ margin: 0 }}>Shoppers ask on a product page. Answer here and it shows under that product.</p>
        </div>
        {data && (
          <Segmented label="Show" value={filter} onChange={setFilter}
            options={[{ value: 'pending', label: `Needs an answer (${count(data.counts.pending)})` }, { value: 'published', label: `On the shop (${count(data.counts.published)})` },
              { value: 'hidden', label: 'Hidden' }, { value: '', label: 'All' }]} />
        )}
      </div>
      {error ? <ErrorNotice title="Questions didn’t load" message={error} onRetry={load} />
        : !data ? <div role="status" aria-label="Loading questions"><SkeletonTable rows={3} columns={4} /></div>
        : data.questions.length === 0 ? (
          <EmptyState icon="inbox" compact tone={filter === 'pending' ? 'done' : 'plain'}
            title={filter === 'pending' ? 'No question waits for an answer' : 'No questions here'}
            line="An “Ask a question” box sits under the reviews on every product page." />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Product</th><th>Question</th><th>From</th><th>Status</th>{canEdit && <th><span className="sr-only">Actions</span></th>}</tr></thead>
              <tbody>
                {data.questions.map((q) => {
                  const [tone, label] = STATUS[q.status];
                  return (
                    <tr key={q.id}>
                      <td className="wrap"><strong>{q.product}</strong></td>
                      <td className="wrap">
                        {q.question}
                        {q.answer && <div className="small muted">Your answer: {q.answer}</div>}
                      </td>
                      <td className="small">
                        {q.asker_name || 'A shopper'}
                        {q.email && <div className="muted"><a href={`mailto:${q.email}`}>{q.email}</a></div>}
                        <div className="muted">{formatDate(q.created_at)}</div>
                      </td>
                      <td><span className={`badge ${tone}`}>{label}</span></td>
                      {canEdit && (
                        <td className="row-actions">
                          <button className="small primary" disabled={busy} onClick={() => setAnswering(q)}>{q.answer ? 'Edit answer' : 'Answer'}</button>{' '}
                          {q.status !== 'hidden' && <button className="small" disabled={busy} onClick={() => save(q, 'hidden')}>Hide</button>}
                          {q.status === 'hidden' && q.answer && <button className="small" disabled={busy} onClick={() => save(q, 'published')}>Show again</button>}
                        </td>
                      )}
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      {answering && <AnswerForm question={answering} busy={busy} onClose={() => setAnswering(null)} onSave={(answer) => save(answering, 'published', answer)} />}
    </section>
  );
}

function AnswerForm({ question, busy, onClose, onSave }: { question: Question; busy: boolean; onClose: () => void; onSave: (answer: string) => void }) {
  const [answer, setAnswer] = useState(question.answer || '');
  const submit = (e: FormEvent) => { e.preventDefault(); if (answer.trim()) onSave(answer.trim()); };
  return (
    <Modal title={`Answer a question about ${question.product}`} onClose={onClose}>
      <form onSubmit={submit} className="stack">
        <blockquote style={{ margin: 0 }}>{question.question}</blockquote>
        <label>Your answer
          <textarea required rows={4} maxLength={MAX_ANSWER} value={answer} onChange={(e) => setAnswer(e.target.value)} placeholder="Shown under the question on the product page" />
        </label>
        {question.email && <p className="muted small" style={{ margin: 0 }}>The shopper left an email. Saving doesn’t email them; write to {question.email} if you want them to know.</p>}
        <div className="form-actions"><button className="primary" disabled={busy || !answer.trim()}>Save and show on the shop</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
