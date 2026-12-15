import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Ongoing feedback: short private notes between colleagues at any time, not only at review time.
// Public praise stays in Kudos. Server side: hr.feedback_note* in migration 8121.
export default function OngoingFeedback() {
  return <AppShell><FeedbackNotesApp /></AppShell>;
}

type Kind = 'praise' | 'suggestion' | 'request';
type Note = {
  id: string; kind: Kind; visibility: 'private' | 'manager'; body: string; from_id: string; from: string; to_id: string; to: string;
  reply_to: string | null; created_at: string; box: 'received' | 'sent' | 'team';
};
type Data = {
  me: string | null; is_admin: boolean; people: { id: string; name: string; job_title: string | null }[]; notes: Note[];
  quiet: { id: string; name: string; last: string | null; why: string }[];
  counts: { last_30_days: number; praise: number; suggestion: number; request: number };
};
type Form = { to_employee_id: string; kind: Kind; visibility: 'private' | 'manager'; body: string; reply_to?: string };

const KINDS: Record<Kind, string> = { praise: 'Praise', suggestion: 'Suggestion', request: 'Asks for feedback' };
const EMPTY: Form = { to_employee_id: '', kind: 'praise', visibility: 'private', body: '' };

function FeedbackNotesApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [box, setBox] = useState<Note['box']>('received');
  const [form, setForm] = useState<Form | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(() => {
    setError('');
    rpc<Data>('hr', 'feedback_notes_overview').then(setData).catch((err) => setError(err.message));
  }, []);
  useEffect(() => { load(); }, [load]);

  const send = (e: FormEvent) => {
    e.preventDefault();
    if (!form) return;
    run(async () => {
      try {
        await rpc('hr', 'feedback_note_send', { p_data: form });
        toast.success('Feedback sent');
        setForm(null);
        load();
      } catch (err: any) {
        toast.error(err.message || 'That did not send');
      }
    });
  };
  const remove = (n: Note) => {
    if (!window.confirm('Delete this feedback? The other person will no longer see it.')) return;
    run(async () => {
      try {
        await rpc('hr', 'feedback_note_delete', { p_id: n.id });
        toast.success('Feedback deleted');
        load();
      } catch (err: any) {
        toast.error(err.message || 'That did not delete');
      }
    });
  };

  const notes = (data?.notes || []).filter((n) => n.box === box);
  const count = (b: Note['box']) => (data?.notes || []).filter((n) => n.box === b).length;

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Ongoing feedback</h1>
          <p className="muted">Give or ask for feedback any time. Notes are private to the two of you unless you share them with the person&apos;s manager.</p>
        </div>
        <button className="primary" disabled={!data?.me} onClick={() => setForm({ ...EMPTY })}>Give feedback</button>
      </div>

      {error ? <ErrorNotice message={error} onRetry={load} /> : !data ? <><SkeletonStats count={4} /><SkeletonTable rows={4} columns={3} /></> : (
        <>
          {!data.me && <p className="notice" role="status">Your login is not linked to a staff record yet, so you cannot send or receive feedback. Ask an admin to link it on the People page.</p>}
          <div className="stats">
            <div className="card"><div className="stat-label">Notes in the last 30 days</div><div className="stat-value">{data.counts.last_30_days}</div></div>
            <div className="card"><div className="stat-label">Praise</div><div className="stat-value">{data.counts.praise}</div></div>
            <div className="card"><div className="stat-label">Suggestions</div><div className="stat-value">{data.counts.suggestion}</div></div>
            <div className="card"><div className="stat-label">Requests</div><div className="stat-value">{data.counts.request}</div></div>
          </div>

          {data.quiet.length > 0 && (
            <div className="card">
              <h3>No feedback for 60 days</h3>
              <p className="muted small">{data.is_admin ? 'Everyone' : 'People who report to you'} who has not heard anything in two months. A short note goes a long way.</p>
              <ul>
                {data.quiet.slice(0, 10).map((q) => (
                  <li key={q.id}>
                    <strong>{q.name}</strong> <span className="muted small">{q.why}</span>{' '}
                    {data.me && q.id !== data.me && <button onClick={() => setForm({ ...EMPTY, to_employee_id: q.id })}>Give feedback</button>}
                  </li>
                ))}
              </ul>
              {data.quiet.length > 10 && <p className="muted small">And {data.quiet.length - 10} more.</p>}
            </div>
          )}

          <div className="report-filters">
            <Segmented label="Show notes" value={box} onChange={setBox} options={[
              { value: 'received', label: `Received ${count('received')}` },
              { value: 'sent', label: `Sent ${count('sent')}` },
              { value: 'team', label: `My team ${count('team')}`, disabled: !count('team') }
            ]} />
          </div>

          {notes.length === 0 ? (
            <div className="card">
              <EmptyState icon="chat" title="Nothing here yet"
                line={box === 'received' ? 'Ask a colleague how something went. Choose "Asks for feedback" when you write.' : 'Notes you send will show here.'}
                action={data.me ? { label: 'Give feedback', onClick: () => setForm({ ...EMPTY }) } : undefined} />
            </div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>When</th><th>{box === 'sent' ? 'To' : 'From'}</th><th>Type</th><th>Note</th><th /></tr></thead>
                <tbody>
                  {notes.map((n) => (
                    <tr key={n.id}>
                      <td>{n.created_at.slice(0, 10)}</td>
                      <td>{box === 'sent' ? n.to : box === 'team' ? `${n.from} to ${n.to}` : n.from}</td>
                      <td><span className={`badge ${n.kind === 'praise' ? 'paid' : 'draft'}`}>{KINDS[n.kind]}</span>{n.visibility === 'manager' && <div className="muted small">Shared with manager</div>}</td>
                      <td className="wrap">{n.body}</td>
                      <td>
                        {n.box === 'received' && <button onClick={() => setForm({ ...EMPTY, to_employee_id: n.from_id, reply_to: n.id, kind: n.kind === 'request' ? 'suggestion' : 'praise' })}>Reply</button>}
                        {n.box === 'sent' && <button disabled={busy} onClick={() => remove(n)}>Delete</button>}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}

      {form && data && (
        <form className="card" onSubmit={send}>
          <h3>{form.reply_to ? 'Reply' : 'Give feedback'}</h3>
          <div className="form-grid">
            <label>To<select required disabled={!!form.reply_to} value={form.to_employee_id} onChange={(e) => setForm({ ...form, to_employee_id: e.target.value })}>
              <option value="">Choose a colleague</option>
              {data.people.map((p) => <option key={p.id} value={p.id}>{p.name}{p.job_title ? `, ${p.job_title}` : ''}</option>)}
            </select></label>
            <label>Type<select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value as Kind })}>
              <option value="praise">Praise</option>
              <option value="suggestion">Suggestion</option>
              <option value="request">Ask them for feedback</option>
            </select></label>
            <label>Who can see it<select value={form.visibility} onChange={(e) => setForm({ ...form, visibility: e.target.value as Form['visibility'] })}>
              <option value="private">Just the two of us</option>
              <option value="manager">Also their manager</option>
            </select></label>
            <label style={{ gridColumn: '1 / -1' }}>Note<textarea required maxLength={2000} rows={4}
              placeholder={form.kind === 'request' ? 'How did my handover to the night shift go?' : 'Be specific: what happened and why it mattered.'}
              value={form.body} onChange={(e) => setForm({ ...form, body: e.target.value })} /></label>
          </div>
          <div className="actions"><button type="button" onClick={() => setForm(null)}>Cancel</button><button className="primary" disabled={busy}>Send</button></div>
        </form>
      )}
    </div>
  );
}
