import { useRouter } from 'next/router';
import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Meter, Person, Pill, Stat, Tabs, confirmDelete, day, dueText, openRow, todayIso } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

// 360 feedback: HR or a line manager asks a person's manager, peers, reports and the person themselves for
// feedback. Raters answer here. Results are anonymised: small groups are pooled or held back, and nobody can read
// one rater's answers. Server side: hr.feedback_* in migration 922b.
export default function Feedback360() {
  return <AppShell><FeedbackApp /></AppShell>;
}

type Rel = 'self' | 'manager' | 'peer' | 'report' | 'other';
type Question = { id: string; kind: 'rating' | 'text'; text: string };
type Answers = Record<string, { rating?: number; text?: string }>;
type Task = {
  rater_id: string; round_id: string; title: string; message: string; due_on: string | null; subject: string; relationship: Rel;
  status: 'pending' | 'submitted'; submitted_at: string | null; questions: Question[]; answers: Answers; open: boolean;
};
type Rater = { id: string; user_id: string; name: string; relationship: Rel; status: 'pending' | 'submitted' };
type Round = {
  id: string; title: string; message: string; due_on: string | null; status: 'open' | 'closed'; subject_employee_id: string; subject: string;
  anonymous_min: number; share_with_subject: boolean; questions: Question[]; created_by: string | null; created_at: string; closed_at: string | null;
  can_manage: boolean; about_me: boolean; asked: number; answered: number; raters: Rater[];
};
type Employee = { id: string; name: string; job_title: string; user_id: string | null; manager_user_id: string | null; report_user_ids: string[] };
type Data = { can_manage: boolean; can_start: boolean; default_questions: Question[]; people: Person[]; tasks: Task[]; rounds: Round[]; employees: Employee[] };
type Result = {
  title: string; subject: string; status: string; anonymous_min: number; asked: number; answered: number; hidden: number;
  groups: { bucket: string; answers: number }[];
  questions: { id: string; kind: string; text: string; overall: number | null; overall_count: number;
    by_group: { bucket: string; average: number | null; count: number }[]; comments: { bucket: string; text: string }[] }[];
};

const REL: Record<Rel, string> = { self: 'Self', manager: 'Manager', peer: 'Peer', report: 'Direct report', other: 'Other' };
const BUCKET: Record<string, string> = { self: 'Self', manager: 'Manager', peer: 'Peers', report: 'Direct reports', other: 'Others', others: 'Others (pooled)', hidden: 'Held back' };
const TITLE = '360 feedback';
const LINE = 'Ask a person’s manager, peers and team for feedback. Answers are pooled so nobody can be picked out.';

function Page({ actions, children }: { actions?: ReactNode; children: ReactNode }) {
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div><h1>{TITLE}</h1><p className="muted">{LINE}</p></div>
        {actions && <div className={g.actions}>{actions}</div>}
      </div>
      {children}
    </div>
  );
}

function FeedbackApp() {
  const router = useRouter();
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'tasks' | 'rounds'>('tasks');
  const [answering, setAnswering] = useState<Task | null>(null);
  const [openId, setOpenId] = useState<string | null>(null);
  const [editing, setEditing] = useState<Round | 'new' | null>(null);
  const [resultsId, setResultsId] = useState<string | null>(null);

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('hr', 'feedback_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  useEffect(() => {
    if (!data) return;
    const answer = typeof router.query.answer === 'string' ? router.query.answer : null;
    const results = typeof router.query.results === 'string' ? router.query.results : null;
    if (answer) { const t = data.tasks.find((x) => x.round_id === answer && x.status === 'pending'); if (t) setAnswering(t); }
    if (results) { setTab('rounds'); setResultsId(results); }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [data?.tasks.length, router.query.answer, router.query.results]);

  if (!data) return <Page>{error ? <ErrorNotice message={error} onRetry={load} /> : <><SkeletonStats count={3} /><SkeletonTable rows={5} /></>}</Page>;
  const pending = data.tasks.filter((t) => t.status === 'pending' && t.open);
  const openRounds = data.rounds.filter((r) => r.status === 'open');
  const open = data.rounds.find((r) => r.id === openId) || null;
  const showRounds = data.can_start || data.rounds.length > 0;

  return (
    <Page actions={data.can_start ? <button className="primary" onClick={() => setEditing('new')}>Start feedback</button> : undefined}>
      <div className="stats">
        <Stat label="Waiting for your feedback" value={pending.length} tone={pending.length ? 'warn' : 'good'} note={pending.length ? 'Answer from the list below' : 'Nothing to answer right now'} />
        {showRounds && <Stat label="Open rounds" value={openRounds.length} note={`${openRounds.reduce((a, r) => a + r.answered, 0)} of ${openRounds.reduce((a, r) => a + r.asked, 0)} answers in`} />}
        {showRounds && <Stat label="Closed rounds" value={data.rounds.length - openRounds.length} />}
      </div>
      {showRounds && <Tabs<'tasks' | 'rounds'> value={tab} onChange={setTab} options={[{ id: 'tasks', label: `Asked of me (${pending.length})` }, { id: 'rounds', label: `Rounds (${data.rounds.length})` }]} />}

      {tab === 'tasks' && (
        <div className="card table-wrap">
          {data.tasks.length === 0 ? <EmptyState icon="chat" title="No feedback asked of you" line="When someone asks for your feedback on a colleague it shows here and in the bell." /> : (
            <table>
              <thead><tr><th>About</th><th>Round</th><th>You are their</th><th>Due</th><th>Status</th></tr></thead>
              <tbody>
                {data.tasks.map((t) => (
                  <tr key={t.rater_id} {...openRow(() => (t.status === 'pending' && t.open ? setAnswering(t) : undefined))}>
                    <td><strong>{t.subject}</strong></td>
                    <td className="wrap">{t.title}</td>
                    <td>{REL[t.relationship]}</td>
                    <td>{t.due_on ? dueText(t.due_on) : '-'}</td>
                    <td>{t.status === 'submitted' ? <Pill tone="good">Sent {day(t.submitted_at)}</Pill> : t.open ? <button className="small primary">Answer</button> : <Pill tone="muted">Closed</Pill>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}

      {tab === 'rounds' && (
        <div className="card table-wrap">
          {data.rounds.length === 0 ? (
            <EmptyState icon="users" title="No feedback rounds yet" line="Start one for a direct report, for example before their appraisal."
              action={data.can_start ? { label: 'Start feedback', onClick: () => setEditing('new') } : undefined} />
          ) : (
            <table>
              <thead><tr><th>About</th><th>Round</th><th>Answers</th><th>Due</th><th>Status</th></tr></thead>
              <tbody>
                {data.rounds.map((r) => (
                  <tr key={r.id} {...openRow(() => (r.can_manage ? setOpenId(r.id) : setResultsId(r.id)))}>
                    <td><strong>{r.subject}</strong>{r.about_me && <div className="muted small">About you</div>}</td>
                    <td className="wrap">{r.title}</td>
                    <td style={{ minWidth: 120 }}><Meter pct={r.asked ? (r.answered / r.asked) * 100 : 0} label={`${r.answered} of ${r.asked}`} /></td>
                    <td>{day(r.due_on)}</td>
                    <td><Pill tone={r.status === 'open' ? 'info' : 'muted'}>{r.status === 'open' ? 'Open' : 'Closed'}</Pill></td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}

      <Drawer open={!!open} title={open ? `${open.subject}: ${open.title}` : ''} subtitle={open ? `${open.answered} of ${open.asked} answered · due ${day(open.due_on)}` : ''} width={600}
        onClose={() => setOpenId(null)} footer={open?.status === 'open' ? <button onClick={() => setEditing(open)}>Edit</button> : undefined}>
        {open && <RoundDetail round={open} onChanged={load} onResults={() => setResultsId(open.id)} onDeleted={() => { setOpenId(null); load(); }} />}
      </Drawer>

      {answering && <AnswerForm task={answering} onClose={() => { setAnswering(null); if (router.query.answer) router.replace('/dashboard/hr/feedback', undefined, { shallow: true }); }}
        onSaved={() => { setAnswering(null); load(); }} />}
      {editing && <RoundForm round={editing === 'new' ? null : editing} data={data} onClose={() => setEditing(null)} onSaved={(id) => { setEditing(null); setTab('rounds'); load(); setOpenId(id); }} />}
      {resultsId && <ResultsModal roundId={resultsId} onClose={() => { setResultsId(null); if (router.query.results) router.replace('/dashboard/hr/feedback', undefined, { shallow: true }); }} />}
    </Page>
  );
}

function RoundDetail({ round, onChanged, onResults, onDeleted }: { round: Round; onChanged: () => void; onResults: () => void; onDeleted: () => void }) {
  const { busy, run } = useSubmit();
  const act = (name: string, params: Record<string, unknown>, done: (r: any) => string) => run(async () => {
    try { const r = await rpc('hr', name, params); toast.success(done(r)); onChanged(); } catch (err: any) { toast.error('That did not go through', { detail: err.message }); }
  });
  const remove = () => {
    if (!confirmDelete(`the feedback round for ${round.subject} and all its answers`)) return;
    run(async () => {
      try { await rpc('hr', 'feedback_round_delete', { p_round: round.id }); toast.success('Round deleted'); onDeleted(); } catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
    });
  };
  return (
    <div>
      <div className={g.section}>
        <div className={g.actions}>
          <button className="small primary" onClick={onResults}>See results</button>
          {round.status === 'open' && <button className="small" disabled={busy || round.answered === round.asked} onClick={() => act('feedback_remind', { p_round: round.id }, (n) => `Reminded ${n} ${n === 1 ? 'person' : 'people'}`)}>Remind</button>}
          {round.status === 'open'
            ? <button className="small" disabled={busy} onClick={() => act('feedback_round_status', { p_round: round.id, p_status: 'closed' }, () => (round.share_with_subject ? 'Closed and shared with them' : 'Closed'))}>Close round</button>
            : <button className="small" disabled={busy} onClick={() => act('feedback_round_status', { p_round: round.id, p_status: 'open' }, () => 'Reopened')}>Reopen</button>}
        </div>
        <p className="muted small" style={{ marginBottom: 0 }}>
          Groups with fewer than {round.anonymous_min} answers are pooled or held back. {round.share_with_subject ? 'The person sees the results when you close the round.' : 'Results are not shared with the person.'}
        </p>
      </div>
      <div className={g.section}>
        <h4>People asked<span className="muted small">{round.answered} of {round.asked} answered</span></h4>
        <ul className={g.list}>
          {round.raters.map((x) => (
            <li key={x.id}><span>{x.name} <span className="muted small">{REL[x.relationship]}</span></span>
              <Pill tone={x.status === 'submitted' ? 'good' : 'warn'}>{x.status === 'submitted' ? 'Answered' : 'Waiting'}</Pill></li>
          ))}
        </ul>
        <p className="muted small">You can see who has answered, never what they said.</p>
      </div>
      {round.message && <div className={g.section}><h4>Message to raters</h4><pre className={g.doc}>{round.message}</pre></div>}
      <div className={g.actions}><button className="small danger" disabled={busy} onClick={remove}>Delete round</button></div>
    </div>
  );
}

function AnswerForm({ task, onClose, onSaved }: { task: Task; onClose: () => void; onSaved: () => void }) {
  const [answers, setAnswers] = useState<Answers>(task.answers || {});
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const missing = task.questions.filter((q) => q.kind === 'rating' && !answers[q.id]?.rating).length;
  const set = (id: string, patch: { rating?: number; text?: string }) => setAnswers((a) => ({ ...a, [id]: { ...a[id], ...patch } }));
  const save = (submit: boolean) => run(async () => {
    try {
      setError('');
      await rpc('hr', 'feedback_respond', { p_rater: task.rater_id, p_answers: answers, p_submit: submit });
      toast.success(submit ? 'Feedback sent. Thank you.' : 'Saved. You can finish later.');
      onSaved();
    } catch (err: any) { setError(err.message); }
  });
  const submit = (e: FormEvent) => { e.preventDefault(); save(true); };
  return (
    <Modal title={`Feedback for ${task.subject}`} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        {task.message && <p className="muted" style={{ whiteSpace: 'pre-wrap', margin: 0 }}>{task.message}</p>}
        <p className="notice" style={{ margin: 0 }}>
          {task.relationship === 'manager' ? 'As their manager, your answers are shown as the manager’s view.'
            : task.relationship === 'self' ? 'This is your own view of yourself. It is shown next to what others said.'
            : 'Your name is never shown with your answers. They are pooled with others in your group.'}
        </p>
        {task.questions.map((q, i) => (
          <div key={q.id} style={{ display: 'grid', gap: 6 }}>
            <strong style={{ fontWeight: 500 }}>{i + 1}. {q.text}</strong>
            {q.kind === 'rating' && (
              <div role="radiogroup" aria-label={q.text} style={{ display: 'flex', flexWrap: 'wrap', gap: 12 }}>
                {[1, 2, 3, 4, 5].map((n) => (
                  <label key={n} style={{ display: 'inline-flex', gap: 4, alignItems: 'center', fontWeight: 400 }}>
                    <input type="radio" name={q.id} checked={answers[q.id]?.rating === n} onChange={() => set(q.id, { rating: n })} />
                    {n}{n === 1 ? ' Rarely' : n === 5 ? ' Always' : ''}
                  </label>
                ))}
              </div>
            )}
            <textarea rows={q.kind === 'text' ? 3 : 2} maxLength={4000} aria-label={`${q.text} comment`} value={answers[q.id]?.text || ''}
              onChange={(e) => set(q.id, { text: e.target.value })} placeholder={q.kind === 'text' ? 'Your answer' : 'Example or comment (optional)'} />
          </div>
        ))}
        {missing > 0 && <span className="muted small">{missing} rating {missing === 1 ? 'question has' : 'questions have'} no answer yet.</span>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button type="button" disabled={busy} onClick={() => save(false)}>Save for later</button>
          <button className="primary" disabled={busy || missing > 0}>Send feedback</button>
        </div>
      </form>
    </Modal>
  );
}

function RoundForm({ round, data, onClose, onSaved }: { round: Round | null; data: Data; onClose: () => void; onSaved: (id: string) => void }) {
  const [form, setForm] = useState({
    subject_employee_id: round?.subject_employee_id || '', title: round?.title || '', message: round?.message || '',
    due_on: round?.due_on || '', anonymous_min: String(round?.anonymous_min || 3), share_with_subject: round?.share_with_subject || false
  });
  const [questions, setQuestions] = useState<Question[]>(round?.questions || data.default_questions);
  const [raters, setRaters] = useState<{ user_id: string; relationship: Rel }[]>(round?.raters.map((r) => ({ user_id: r.user_id, relationship: r.relationship })) || []);
  const [pick, setPick] = useState({ user_id: '', relationship: 'peer' as Rel });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = <K extends keyof typeof form>(k: K, v: (typeof form)[K]) => setForm((f) => ({ ...f, [k]: v }));
  const subject = data.employees.find((e) => e.id === form.subject_employee_id);
  const name = (id: string) => data.people.find((p) => p.id === id)?.name || 'Someone';
  const add = (user_id: string, relationship: Rel) => { if (user_id && !raters.some((r) => r.user_id === user_id)) setRaters((r) => [...r, { user_id, relationship }]); };
  const answered = round?.answered || 0;

  useEffect(() => {
    if (!round && subject && !form.title) set('title', `360 feedback, ${new Date().toLocaleDateString('en-US', { month: 'long', year: 'numeric' })}`);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [subject?.id]);

  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        setError('');
        const id = await rpc<string>('hr', 'feedback_round_save', { p_id: round?.id || null, p_data: { ...form, questions, raters } });
        toast.success(round ? 'Saved' : 'Feedback asked for', { detail: 'Everyone asked has been told in the bell.' });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={round ? 'Edit feedback round' : 'Start feedback'} onClose={onClose}>
      <form onSubmit={save} className={g.fields}>
        <div className="form-grid">
          <label>About<select required disabled={!!round} value={form.subject_employee_id} onChange={(e) => { set('subject_employee_id', e.target.value); setRaters([]); }}>
            <option value="">Choose a person</option>
            {data.employees.map((e) => <option key={e.id} value={e.id}>{e.name}{e.job_title ? `, ${e.job_title}` : ''}</option>)}</select></label>
          <label>Title<input required maxLength={160} value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
          <label>Due<input type="date" min={todayIso()} value={form.due_on} onChange={(e) => set('due_on', e.target.value)} /></label>
          <label>Smallest group shown<select value={form.anonymous_min} onChange={(e) => set('anonymous_min', e.target.value)}>
            {[2, 3, 4, 5].map((n) => <option key={n} value={n}>{n} answers</option>)}</select></label>
        </div>
        <label>Message to raters<textarea rows={2} maxLength={2000} value={form.message} onChange={(e) => set('message', e.target.value)} placeholder="Why you are asking and how the feedback will be used" /></label>
        <label className="small"><input type="checkbox" checked={form.share_with_subject} onChange={(e) => set('share_with_subject', e.target.checked)} /> Share the results with the person when the round closes</label>

        <fieldset style={{ border: 0, padding: 0, margin: 0 }}>
          <legend className="small" style={{ marginBottom: 6 }}>People to ask ({raters.length})</legend>
          {subject && (
            <div className={g.actions} style={{ marginBottom: 8 }}>
              {subject.manager_user_id && <button type="button" className="small" onClick={() => add(subject.manager_user_id!, 'manager')}>Add their manager</button>}
              {subject.report_user_ids.length > 0 && <button type="button" className="small" onClick={() => subject.report_user_ids.forEach((u) => add(u, 'report'))}>Add their reports</button>}
              {subject.user_id && <button type="button" className="small" onClick={() => add(subject.user_id!, 'self')}>Add self review</button>}
            </div>
          )}
          <ul className={g.list}>
            {raters.map((r) => (
              <li key={r.user_id}><span>{name(r.user_id)} <span className="muted small">{REL[r.relationship]}</span></span>
                <button type="button" className="small" disabled={round?.raters.some((x) => x.user_id === r.user_id && x.status === 'submitted')}
                  onClick={() => setRaters((all) => all.filter((x) => x.user_id !== r.user_id))}>Remove</button></li>
            ))}
          </ul>
          <div className="form-grid">
            <label>Person<select value={pick.user_id} onChange={(e) => setPick((p) => ({ ...p, user_id: e.target.value }))}>
              <option value="">Choose</option>
              {data.people.filter((p) => p.id !== subject?.user_id && !raters.some((r) => r.user_id === p.id)).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
            <label>Works with them as<select value={pick.relationship} onChange={(e) => setPick((p) => ({ ...p, relationship: e.target.value as Rel }))}>
              {(['manager', 'peer', 'report', 'other'] as Rel[]).map((r) => <option key={r} value={r}>{REL[r]}</option>)}</select></label>
          </div>
          <button type="button" className="small" disabled={!pick.user_id} onClick={() => { add(pick.user_id, pick.relationship); setPick({ user_id: '', relationship: 'peer' }); }}>Add person</button>
        </fieldset>

        <fieldset style={{ border: 0, padding: 0, margin: 0 }} disabled={answered > 0}>
          <legend className="small" style={{ marginBottom: 6 }}>Questions{answered > 0 ? ' (locked, someone has answered)' : ''}</legend>
          {questions.map((q, i) => (
            <div key={q.id} className="form-grid" style={{ alignItems: 'end' }}>
              <label>Question {i + 1}<input required maxLength={300} value={q.text} onChange={(e) => setQuestions((all) => all.map((x) => (x.id === q.id ? { ...x, text: e.target.value } : x)))} /></label>
              <label>Answer as<select value={q.kind} onChange={(e) => setQuestions((all) => all.map((x) => (x.id === q.id ? { ...x, kind: e.target.value as Question['kind'] } : x)))}>
                <option value="rating">Rating 1 to 5</option><option value="text">Written</option></select></label>
              <button type="button" className="small" disabled={questions.length <= 1} onClick={() => setQuestions((all) => all.filter((x) => x.id !== q.id))}>Remove</button>
            </div>
          ))}
          {questions.length < 20 && <button type="button" className="small" onClick={() => setQuestions((all) => [...all, { id: `q${Date.now()}`, kind: 'rating', text: '' }])}>Add question</button>}
        </fieldset>

        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy || !form.subject_employee_id || raters.length === 0}>{round ? 'Save' : 'Ask for feedback'}</button>
        </div>
      </form>
    </Modal>
  );
}

function ResultsModal({ roundId, onClose }: { roundId: string; onClose: () => void }) {
  const [res, setRes] = useState<Result | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    rpc<Result>('hr', 'feedback_results', { p_round: roundId }).then(setRes).catch((err) => setError(err.message));
  }, [roundId]);
  const fmt = (v: number | null) => (v === null || v === undefined ? '-' : Number(v).toFixed(1));
  return (
    <Modal title={res ? `${res.subject}: results` : 'Results'} onClose={onClose}>
      {!res ? (error ? <ErrorNotice message={error} /> : <p className="muted">Loading…</p>) : (
        <div className={g.fields}>
          <p className="muted small" style={{ margin: 0 }}>
            {res.answered} of {res.asked} answered. {res.groups.filter((x) => x.bucket !== 'hidden').map((x) => `${BUCKET[x.bucket]} ${x.answers}`).join(', ')}.
            {res.hidden > 0 && ` ${res.hidden} ${res.hidden === 1 ? 'answer is' : 'answers are'} held back because the group is smaller than ${res.anonymous_min}.`}
            {' '}The overall score leaves out the self review.
          </p>
          {res.questions.map((q, i) => (
            <div key={q.id} className={g.section}>
              <h4>{i + 1}. {q.text}{q.kind === 'rating' && <span className="muted small">{fmt(q.overall)} of 5</span>}</h4>
              {q.kind === 'rating' && q.by_group.length > 0 && (
                <dl className={g.kv}>
                  {q.by_group.map((b) => <div key={b.bucket}><dt>{BUCKET[b.bucket]}</dt><dd>{fmt(b.average)} <span className="muted small">({b.count})</span></dd></div>)}
                </dl>
              )}
              {q.comments.length > 0 && (
                <ul className={g.list}>
                  {q.comments.map((c, k) => <li key={k}><span style={{ whiteSpace: 'pre-wrap' }}>{c.text}</span><span className="muted small">{BUCKET[c.bucket]}</span></li>)}
                </ul>
              )}
              {q.kind === 'text' && q.comments.length === 0 && <span className="muted small">No written answers that can be shown.</span>}
            </div>
          ))}
          <div className="form-actions"><button type="button" onClick={onClose}>Close</button></div>
        </div>
      )}
    </Modal>
  );
}
