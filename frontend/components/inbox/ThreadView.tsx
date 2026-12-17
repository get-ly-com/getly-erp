import { FormEvent, useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { CHANNELS, InboxRow, STATUS_BADGE, STATUS_LABEL, Status, TeamMember, Thread, assignTo, loadThread, sendReply, setStatus } from '@/lib/crmInbox';
import useSubmit from '@/lib/useSubmit';
import s from './inbox.module.css';

type Props = { row: InboxRow; team: TeamMember[]; onChanged: () => void };

export default function ThreadView({ row, team, onChanged }: Props) {
  const [thread, setThread] = useState<Thread | null>(null);
  const [error, setError] = useState('');
  const [text, setText] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setThread(await loadThread(row)); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [row]);
  useEffect(() => { setThread(null); setText(''); load(); }, [load]);

  const act = (task: () => Promise<unknown>, done: string) => run(async () => {
    try { await task(); toast.success(done); await load(); onChanged(); }
    catch (err: any) { toast.error(err.message); }
  });

  const reply = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { const done = await sendReply(row, text); setText(''); toast.success(done); await load(); onChanged(); }
      catch (err: any) { toast.error(err.message); }
    });
  };

  const meta = CHANNELS[row.channel];
  return (
    <section className="card stack">
      <div className="row" style={{ justifyContent: 'space-between', flexWrap: 'wrap', gap: 8 }}>
        <div>
          <h2 style={{ margin: 0 }}>{row.customer_name || row.address || 'Unknown'}</h2>
          <div className="muted small">{meta.label}{row.address ? ` · ${row.address}` : ''}{row.subject ? ` · ${row.subject}` : ''}</div>
        </div>
        <span className={`badge ${STATUS_BADGE[row.status]}`}>{STATUS_LABEL[row.status]}</span>
      </div>

      {!meta.readOnly && thread && (
        <div className="row" style={{ gap: 12, flexWrap: 'wrap', alignItems: 'end' }}>
          <label>Assigned to{' '}
            <select value={row.assignee || ''} disabled={busy}
              onChange={(e) => act(() => assignTo(row, e.target.value || null), e.target.value ? 'Assigned' : 'Unassigned')}>
              <option value="">Nobody</option>
              {team.map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}
            </select>
          </label>
          <label>Status{' '}
            <select value={row.status} disabled={busy}
              onChange={(e) => act(() => setStatus(row, e.target.value as Status), 'Status changed')}>
              {thread.statuses.map((st) => <option key={st} value={st}>{STATUS_LABEL[st]}</option>)}
              {!thread.statuses.includes(row.status) && <option value={row.status}>{STATUS_LABEL[row.status]}</option>}
            </select>
          </label>
          {thread.link && <a href={thread.link} target="_blank" rel="noopener noreferrer">Open on the network</a>}
        </div>
      )}

      {error ? <ErrorNotice title="This conversation didn’t load" message={error} onRetry={load} />
        : !thread ? <SkeletonText lines={4} />
        : (
          <div className={s.messages}>
            {thread.messages.length === 0 && <p className="muted">No messages yet.</p>}
            {thread.messages.map((m) => (
              <div key={m.key} className={`${s.bubble} ${s[m.from]}`}>
                {m.body}
                <div className={s.bubbleMeta}>
                  {m.name ? `${m.name} · ` : ''}{m.at ? formatDate(m.at) : ''}{m.note ? ` · ${m.note}` : ''}
                </div>
              </div>
            ))}
          </div>
        )}

      {thread && (thread.canReply ? (
        <form className="stack" onSubmit={reply}>
          <label>Reply
            <textarea rows={3} maxLength={2000} value={text} onChange={(e) => setText(e.target.value)} placeholder="Write your reply" />
          </label>
          <div className="row" style={{ justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
            <span className="muted small">{thread.replyHint}</span>
            <button className="primary" disabled={busy || !text.trim()} aria-busy={busy || undefined}>{busy ? 'Sending…' : 'Send reply'}</button>
          </div>
        </form>
      ) : <p className="muted small">{thread.replyHint}</p>)}
    </section>
  );
}
