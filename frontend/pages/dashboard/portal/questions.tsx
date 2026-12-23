import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import PortalNav from '@/components/PortalNav';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonText } from '@/components/Skeleton';
import { confirmDialog } from '@/components/ConfirmDialog';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

// Customer questions (migrations 8280 and 9320): customers ask in the portal and staff answer; one answer can be marked best.
// A question is private to the person who asked until staff show it to all customers, who never see the name.
// Questions open 2+ days with no answer are flagged "waiting".

type Answer = { id: string; body: string; by_staff: boolean; best: boolean; created_at: string };
type Question = { id: string; asked_by: string; question: string; status: 'open' | 'answered' | 'hidden';
  created_at: string; waiting: boolean; shared: boolean; emails: boolean; answers: Answer[] };

const FILTERS: { value: string; label: string }[] = [
  { value: '', label: 'All' }, { value: 'open', label: 'Open' }, { value: 'answered', label: 'Answered' }, { value: 'hidden', label: 'Hidden' }
];

export default function PortalQuestions() {
  return <AppShell><Questions /></AppShell>;
}

function Questions() {
  const [status, setStatus] = useState('open');
  const [list, setList] = useState<Question[] | null>(null);
  const [error, setError] = useState('');
  const [replies, setReplies] = useState<Record<string, string>>({});
  const [toAll, setToAll] = useState<Record<string, boolean>>({});
  const [ask, setAsk] = useState({ by: '', text: '' });
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setList(await rpc<Question[]>('crm', 'cp_questions_list', { p_status: status || null })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [status]);
  useEffect(() => { load(); }, [load]);

  // The tick is for one answer only: left on, it would make a later private answer public
  const untick = (id: string) => setToAll((t) => ({ ...t, [id]: false }));

  const answer = (q: Question, best: boolean) => {
    const body = (replies[q.id] || '').trim();
    if (body.length < 2) { toast.error('Type an answer first'); return; }
    const showAll = !!toAll[q.id] && !q.shared;
    run(async () => {
      try {
        await rpc('crm', 'cp_answer', { p_question: q.id, p_body: body, p_best: best });
        setReplies((r) => ({ ...r, [q.id]: '' }));
      } catch (err: any) { toast.error('Couldn’t post the answer', { detail: err.message }); return; }
      try {
        if (showAll) await rpc('crm', 'cp_question_share', { p_question: q.id, p_shared: true });
        toast.success('Answer posted', q.emails ? { detail: `${q.asked_by} will get an email.` } : undefined);
      } catch (err: any) { toast.error('The answer is posted, but not shown to all customers', { detail: err.message }); }
      untick(q.id); load();
    });
  };

  const setQ = (q: Question, s: Question['status']) => run(async () => {
    try { await rpc('crm', 'cp_question_status', { p_question: q.id, p_status: s }); untick(q.id); load(); }
    catch (err: any) { toast.error('Couldn’t change the question', { detail: err.message }); }
  });

  const share = async (q: Question) => {
    if (!q.shared && !(await confirmDialog('Show this question to all customers? They see the question and its answers, never the name. Check nothing in them is private.'))) return;
    run(async () => {
      try {
        await rpc('crm', 'cp_question_share', { p_question: q.id, p_shared: !q.shared });
        toast.success(q.shared ? 'Now private again' : 'Now shown to all customers'); untick(q.id); load();
      } catch (err: any) { toast.error('Couldn’t change who sees it', { detail: err.message }); }
    });
  };

  const add = () => {
    if (ask.text.trim().length < 5) { toast.error('Type the question (5 letters or more)'); return; }
    run(async () => {
      try {
        await rpc('crm', 'cp_question_add', { p_asked_by: ask.by, p_question: ask.text });
        toast.success('Question added'); setAsk({ by: '', text: '' }); load();
      } catch (err: any) { toast.error('Couldn’t add the question', { detail: err.message }); }
    });
  };

  return (
    <div className="stack">
      <PortalNav />
      <div className="page-head"><div>
        <h1>Customer questions</h1>
        <p className="muted">Questions customers ask in the portal. Only the person who asked sees the answer, unless you show it to all customers.</p>
      </div></div>

      <section className="card stack">
        <h2>Add a question you were asked</h2>
        <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
          <input placeholder="Asked by (optional)" maxLength={120} value={ask.by} onChange={(e) => setAsk({ ...ask, by: e.target.value })} />
          <input style={{ flex: 1, minWidth: 240 }} placeholder="The question" maxLength={2000} value={ask.text} onChange={(e) => setAsk({ ...ask, text: e.target.value })} />
          <button className="btn" disabled={busy} onClick={add}>Add</button>
        </div>
      </section>

      <label>Show{' '}
        <select value={status} onChange={(e) => setStatus(e.target.value)}>
          {FILTERS.map((f) => <option key={f.value} value={f.value}>{f.label}</option>)}
        </select>
      </label>

      {error ? <ErrorNotice title="Questions didn’t load" message={error} onRetry={load} />
        : !list ? <SkeletonText lines={6} />
        : list.length === 0 ? <EmptyState tone={status === 'open' ? 'done' : 'plain'} icon="forum"
            title={status === 'open' ? 'No open questions' : 'No questions here'} line="New questions from the portal will show here." />
        : list.map((q) => (
          <article key={q.id} className="card stack">
            <div className="row" style={{ justifyContent: 'space-between', gap: 8 }}>
              <div>
                <strong>{q.question}</strong>
                <div className="muted small">{q.asked_by} · {formatDate(q.created_at)} · {q.status === 'open' ? 'Open' : q.status === 'answered' ? (q.shared ? 'Answered, shown to all customers' : 'Answered, private') : 'Hidden'}</div>
                {q.waiting && <div className="text-danger small">Waiting 2+ days with no answer</div>}
              </div>
              <div className="row" style={{ gap: 6 }}>
                {q.status === 'answered' && <button className="btn small" disabled={busy} onClick={() => share(q)}>{q.shared ? 'Make private' : 'Show to all customers'}</button>}
                {q.status !== 'hidden'
                  ? <button className="btn small" disabled={busy} onClick={() => setQ(q, 'hidden')}>Hide</button>
                  : <button className="btn small" disabled={busy} onClick={() => setQ(q, 'open')}>Show again</button>}
              </div>
            </div>
            {q.answers.map((a) => (
              <div key={a.id} className="card" style={{ marginLeft: 16 }}>
                {a.best && <div className="small"><strong>Best answer</strong></div>}
                <div>{a.body}</div>
                <div className="muted small">{a.by_staff ? 'Your team' : 'Customer'} · {formatDate(a.created_at)}</div>
              </div>
            ))}
            <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
              <textarea rows={2} style={{ flex: 1, minWidth: 240 }} placeholder="Write an answer" maxLength={5000}
                value={replies[q.id] || ''} onChange={(e) => { const v = e.target.value; setReplies((r) => ({ ...r, [q.id]: v })); }} />
              <button className="btn" disabled={busy} onClick={() => answer(q, false)}>Answer</button>
              <button className="btn primary" disabled={busy} onClick={() => answer(q, true)}>Answer as best</button>
              {!q.shared && q.status !== 'hidden' && (
                <label className="row small" style={{ gap: 6, flexBasis: '100%' }}>
                  <input type="checkbox" checked={!!toAll[q.id]} onChange={(e) => { const on = e.target.checked; setToAll((t) => ({ ...t, [q.id]: on })); }} />
                  Also show the question and all its answers to every customer, without the name. Check nothing in them is private.
                </label>
              )}
              {q.shared && <p className="small" style={{ margin: 0, flexBasis: '100%' }}>Every customer will see this answer.</p>}
            </div>
          </article>
        ))}
    </div>
  );
}
