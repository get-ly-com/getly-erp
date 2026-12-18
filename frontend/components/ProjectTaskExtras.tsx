import { FormEvent, useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { Avatar } from '@/components/ProjectForms';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { withMentions } from '@/components/MentionInput';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/projects.module.css';

const EMOJI = ['👍', '❤️', '🎉', '😄', '👀', '🙏'];
const CHANGED = 'project-task-extras-changed';

// Both parts of the drawer load the same extras and refresh together when either one changes something
function useExtras(taskId: string) {
  const [extras, setExtras] = useState<any>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    try { setExtras(await api.get(`/api/projects/tasks/${taskId}/extras`)); setError(''); }
    catch (err) { setError(err instanceof Error ? err.message : 'Could not load this'); }
  }, [taskId]);
  useEffect(() => {
    setExtras(null);
    load();
    window.addEventListener(CHANGED, load);
    return () => window.removeEventListener(CHANGED, load);
  }, [load]);
  return { extras, error, load, tell: () => window.dispatchEvent(new Event(CHANGED)) };
}

const fail = (err: unknown, fallback: string) => toast.error(err instanceof Error ? err.message : fallback);

// Watch, remind, duplicate, template, move, convert, and the plain-English history of a task
export function ProjectTaskTools({ task, tasks, editable, onChanged, onOpen }: {
  task: any; tasks: any[]; editable: boolean; onChanged: () => Promise<void>; onOpen: (id: string) => void;
}) {
  const { extras, error, load, tell } = useExtras(task.id);
  const { busy, run } = useSubmit();
  const [projects, setProjects] = useState<any[] | null>(null);
  const [panel, setPanel] = useState<'' | 'remind' | 'move' | 'template' | 'parent'>('');
  const [name, setName] = useState('');
  const [at, setAt] = useState('');

  const act = (fn: () => Promise<unknown>, done: string) => run(async () => {
    try { await fn(); toast.success(done); setPanel(''); tell(); await onChanged(); } catch (err) { fail(err, 'That did not work'); }
  });
  const openPanel = (next: typeof panel) => {
    setPanel(panel === next ? '' : next);
    if (next === 'move' && !projects) api.get('/api/projects').then((l) => setProjects(l.filter((p: any) => !['done', 'cancelled'].includes(p.status) && p.id !== task.project_id))).catch(() => setProjects([]));
  };
  const watching = !!extras?.i_watch;
  const remind = extras?.reminder;
  const parents = tasks.filter((t) => !t.parent_id && t.id !== task.id);

  return (
    <section className={s.section} aria-label="Task tools">
      <h3>Follow and organise</h3>
      <ErrorNotice message={error} onRetry={load} />
      <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6 }}>
        <button type="button" className="small always" aria-pressed={watching} disabled={busy || !extras}
          onClick={() => act(() => api.post(`/api/projects/tasks/${task.id}/watch`, { on: !watching }), watching ? 'You stopped watching' : 'You are watching this task')}>
          {watching ? 'Stop watching' : 'Watch'}{extras ? ` (${extras.watchers.length})` : ''}
        </button>
        <button type="button" className="small ghost always" onClick={() => openPanel('remind')}>{remind ? 'Reminder set' : 'Remind me'}</button>
        {editable && <button type="button" className="small ghost always" disabled={busy} onClick={() => act(async () => { const r = await api.post(`/api/projects/tasks/${task.id}/duplicate`, {}); onOpen(r.id); }, 'Task duplicated')}>Duplicate</button>}
        {editable && <button type="button" className="small ghost always" onClick={() => openPanel('template')}>Save as template</button>}
        {editable && !task.parent_id && <button type="button" className="small ghost always" onClick={() => openPanel('move')}>Move to another project</button>}
        {editable && task.parent_id && <button type="button" className="small ghost always" disabled={busy} onClick={() => act(() => api.post(`/api/projects/tasks/${task.id}/convert`, { to: 'task' }), 'Now a task')}>Make it a task</button>}
        {editable && !task.parent_id && !tasks.some((t) => t.parent_id === task.id) && parents.length > 0 && <button type="button" className="small ghost always" onClick={() => openPanel('parent')}>Make it a subtask</button>}
      </div>

      {panel === 'remind' && (
        <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6, marginTop: 8, alignItems: 'center' }}>
          <select aria-label="Remind me before the due date" disabled={busy || !task.due_date} defaultValue=""
            onChange={(e) => e.target.value !== '' && act(() => api.post(`/api/projects/tasks/${task.id}/reminder`, { days_before: Number(e.target.value) }), 'Reminder set')}>
            <option value="">{task.due_date ? 'Before the due date…' : 'Set a due date first'}</option>
            <option value="0">On the day</option><option value="1">1 day before</option><option value="2">2 days before</option><option value="7">1 week before</option>
          </select>
          <label>or at <input type="datetime-local" aria-label="Remind me at" value={at} onChange={(e) => setAt(e.target.value)} /></label>
          <button type="button" className="small always" disabled={busy || !at} onClick={() => act(() => api.post(`/api/projects/tasks/${task.id}/reminder`, { remind_at: at }), 'Reminder set')}>Set</button>
          {remind && <button type="button" className="small ghost always" disabled={busy} onClick={() => act(() => api.post(`/api/projects/tasks/${task.id}/reminder`, {}), 'Reminder removed')}>Remove</button>}
        </div>
      )}
      {panel === 'template' && (
        <form style={{ display: 'flex', gap: 6, marginTop: 8 }} onSubmit={(e: FormEvent) => { e.preventDefault(); act(() => api.post('/api/projects/task-templates', { task_id: task.id, name }), 'Template saved'); setName(''); }}>
          <input aria-label="Template name" placeholder="Name this template" maxLength={80} required value={name} onChange={(e) => setName(e.target.value)} />
          <button disabled={busy}>Save</button>
        </form>
      )}
      {panel === 'move' && (
        <div style={{ marginTop: 8 }}>
          {projects === null ? <SkeletonText lines={1} /> : projects.length === 0 ? <p className="muted">There is no other open project.</p> : (
            <select aria-label="Move to project" defaultValue="" disabled={busy}
              onChange={(e) => e.target.value && act(() => api.post(`/api/projects/tasks/${task.id}/move-project`, { project_id: e.target.value }), 'Task moved. Stages matched by name.')}>
              <option value="">Choose a project…</option>
              {projects.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
          )}
          <small className="muted"> Stages match by name. Dependencies are dropped; comments, files and time stay.</small>
        </div>
      )}
      {panel === 'parent' && (
        <select style={{ marginTop: 8 }} aria-label="Parent task" defaultValue="" disabled={busy}
          onChange={(e) => e.target.value && act(() => api.post(`/api/projects/tasks/${task.id}/convert`, { to: 'subtask', parent_id: e.target.value }), 'Now a subtask')}>
          <option value="">Choose the parent task…</option>
          {parents.map((p) => <option key={p.id} value={p.id}>{p.title}</option>)}
        </select>
      )}

      <h3 style={{ marginTop: 16 }}>History</h3>
      {!extras && !error ? <SkeletonText lines={3} /> : (extras?.activity || []).length === 0
        ? <p className="muted" style={{ margin: 0 }}>Nothing has changed on this task yet.</p>
        : (
          <ul style={{ listStyle: 'none', padding: 0, margin: 0, display: 'grid', gap: 6, maxHeight: 260, overflow: 'auto' }}>
            {extras.activity.map((a: any) => (
              <li key={a.id}><span>{a.text}</span> <small className="muted">{new Date(a.at).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })}</small></li>
            ))}
          </ul>
        )}
    </section>
  );
}

// Comment list with replies, edit, six reactions, "give to someone" and resolve
export function ProjectComments({ task, people, editable }: { task: any; people: any[]; editable: boolean }) {
  const { extras, error, load, tell } = useExtras(task.id);
  const { busy, run } = useSubmit();
  const [reply, setReply] = useState<{ id: string; text: string } | null>(null);
  const [edit, setEdit] = useState<{ id: string; text: string } | null>(null);
  const all: any[] = task.comments || [];
  const meta = (id: string) => extras?.comments?.[id] || {};
  const roots = all.filter((c) => !meta(c.id).parent_id);
  const act = (fn: () => Promise<unknown>) => run(async () => { try { await fn(); setReply(null); setEdit(null); tell(); } catch (err) { fail(err, 'That did not work'); } });

  const one = (row: any, nested: boolean) => {
    const m = meta(row.id);
    return (
      <li key={row.id} className={s.comment} style={{ marginLeft: nested ? 28 : 0, opacity: m.resolved ? 0.65 : 1 }}>
        <Avatar name={row.author_name || 'Someone'} size={28} />
        <div style={{ flex: 1 }}>
          <div className={s.commentMeta}>
            <strong style={{ color: 'var(--text)' }}>{row.author_name}</strong> · {new Date(row.created_at).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })}
            {m.edited ? ' · edited' : ''}{m.resolved ? ' · resolved' : ''}{m.assigned_name && !m.resolved ? ` · for ${m.assigned_name}` : ''}
          </div>
          {edit?.id === row.id ? (
            <form onSubmit={(e) => { e.preventDefault(); act(() => api.put(`/api/projects/comments/${row.id}`, { body: edit.text })); }} style={{ display: 'flex', gap: 6 }}>
              <input aria-label="Edit comment" value={edit.text} maxLength={5000} onChange={(e) => setEdit({ id: row.id, text: e.target.value })} />
              <button disabled={busy || !edit.text.trim()}>Save</button>
              <button type="button" className="ghost" onClick={() => setEdit(null)}>Cancel</button>
            </form>
          ) : <div className={s.commentBody}>{withMentions(row.body, people)}</div>}
          <div style={{ display: 'flex', flexWrap: 'wrap', gap: 4, marginTop: 4, alignItems: 'center' }}>
            {EMOJI.map((e) => {
              const n = m.reactions?.[e] || 0;
              const mine = (m.my_reactions || []).includes(e);
              return (n > 0 || editable) && (
                <button key={e} type="button" className="small ghost always" aria-pressed={mine} aria-label={`React ${e}${n ? `, ${n}` : ''}`} disabled={busy}
                  style={{ opacity: n || mine ? 1 : 0.45, fontWeight: mine ? 700 : 400 }}
                  onClick={() => act(() => api.post(`/api/projects/comments/${row.id}/react`, { emoji: e }))}>{e}{n ? ` ${n}` : ''}</button>
              );
            })}
            {editable && !nested && <button type="button" className="small ghost always" onClick={() => setReply({ id: row.id, text: '' })}>Reply</button>}
            {row.mine && editable && <button type="button" className="small ghost always" onClick={() => setEdit({ id: row.id, text: row.body })}>Edit</button>}
            {editable && !nested && (
              <select aria-label="Give this comment to someone" value={m.assigned_to || ''} disabled={busy}
                onChange={(e) => act(() => api.post(`/api/projects/comments/${row.id}/assign`, { user_id: e.target.value || null }))}>
                <option value="">Give to…</option>
                {people.map((p) => <option key={p.user_id} value={p.user_id}>{p.name}</option>)}
              </select>
            )}
            {editable && !nested && (m.assigned_to || m.resolved) && (
              <button type="button" className="small always" disabled={busy} onClick={() => act(() => api.post(`/api/projects/comments/${row.id}/resolve`, { resolved: !m.resolved }))}>{m.resolved ? 'Reopen' : 'Resolve'}</button>
            )}
          </div>
          {reply?.id === row.id && (
            <form onSubmit={(e) => { e.preventDefault(); act(() => api.post(`/api/projects/comments/${row.id}/reply`, { body: reply.text })); }} style={{ display: 'flex', gap: 6, marginTop: 6 }}>
              <input aria-label="Write a reply" placeholder="Write a reply" maxLength={5000} value={reply.text} onChange={(e) => setReply({ id: row.id, text: e.target.value })} />
              <button disabled={busy || !reply.text.trim()}>Reply</button>
              <button type="button" className="ghost" onClick={() => setReply(null)}>Cancel</button>
            </form>
          )}
        </div>
      </li>
    );
  };

  return (
    <>
      <ErrorNotice message={error} onRetry={load} />
      {all.length === 0 && <p className="muted" style={{ margin: 0 }}>No comments yet. Ask a question or share an update.</p>}
      <ul style={{ listStyle: 'none', padding: 0, margin: 0, display: 'grid', gap: 14 }}>
        {roots.map((row) => (
          <li key={row.id} style={{ listStyle: 'none' }}>
            <ul style={{ listStyle: 'none', padding: 0, margin: 0, display: 'grid', gap: 10 }}>
              {one(row, false)}
              {all.filter((c) => meta(c.id).parent_id === row.id).map((c) => one(c, true))}
            </ul>
          </li>
        ))}
      </ul>
    </>
  );
}
