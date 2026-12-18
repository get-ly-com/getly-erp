import { useCallback, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

type Q = { label: string; type: 'text' | 'number' | 'dropdown'; required: boolean; options: string };

// Manage the request forms of one project: build, share the link, switch off, read what came in.
export default function ProjectRequestForms({ projectId, stages, people }: { projectId: string; stages: any[]; people: any[] }) {
  const [forms, setForms] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [log, setLog] = useState<{ id: string; rows: any[] } | null>(null);
  const [draft, setDraft] = useState({ name: '', description: '', mode: 'internal', stage_id: '', assignee_id: '', alert: '', ask_priority: false, ask_due: false });
  const [qs, setQs] = useState<Q[]>([]);
  const { busy, run } = useSubmit();
  const load = useCallback(() => {
    setError('');
    api.get(`/api/projects/forms/project/${projectId}`).then(setForms).catch((e) => setError(e.message));
  }, [projectId]);
  useEffect(() => { setForms(null); load(); }, [load]);

  const act = (task: () => Promise<any>, done: string) => run(async () => {
    try { await task(); toast.success(done); load(); } catch (e: any) { toast.error(e.message || 'That did not work'); }
  });
  const create = (e: React.FormEvent) => {
    e.preventDefault();
    act(async () => {
      await api.post(`/api/projects/forms/project/${projectId}`, {
        name: draft.name, description: draft.description || null, mode: draft.mode, stage_id: draft.stage_id || null,
        assignee_id: draft.assignee_id || null, alert_people: draft.alert ? [draft.alert] : [], ask_priority: draft.ask_priority, ask_due: draft.ask_due,
        fields: qs.filter((q) => q.label.trim()).map((q) => ({ label: q.label, type: q.type, required: q.required,
          options: q.type === 'dropdown' ? q.options.split(',').map((o) => o.trim()).filter(Boolean) : [] }))
      });
      setDraft({ ...draft, name: '', description: '' }); setQs([]);
    }, 'Form created');
  };
  const link = (f: any) => `${typeof window !== 'undefined' ? window.location.origin : ''}/task-request/${f.token}`;
  const patch = (f: any, data: any, done: string) => act(() => api.put(`/api/projects/forms/project/${projectId}/${f.id}`, data), done);
  const showLog = async (f: any) => {
    if (log?.id === f.id) return setLog(null);
    try { setLog({ id: f.id, rows: await api.get(`/api/projects/forms/${f.id}/log`) }); } catch (e: any) { toast.error(e.message); }
  };
  const setQ = (i: number, v: Partial<Q>) => setQs(qs.map((q, n) => (n === i ? { ...q, ...v } : q)));

  return (
    <div style={{ display: 'grid', gap: 'var(--s-3)' }}>
      <ErrorNotice message={error} onRetry={load} />
      <form className="card" onSubmit={create} style={{ padding: 12, display: 'grid', gap: 8 }}>
        <b>New request form</b>
        <div style={{ display: 'flex', flexWrap: 'wrap', gap: 8 }}>
          <label>Name<input required maxLength={150} value={draft.name} onChange={(e) => setDraft({ ...draft, name: e.target.value })} placeholder="Request a change" /></label>
          <label>Who can use it<select value={draft.mode} onChange={(e) => setDraft({ ...draft, mode: e.target.value })}>
            <option value="internal">My team only</option><option value="public">Anyone with the link</option></select></label>
          <label>New tasks go to<select value={draft.stage_id} onChange={(e) => setDraft({ ...draft, stage_id: e.target.value })}>
            <option value="">First stage</option>{stages.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
          <label>Assign to<select value={draft.assignee_id} onChange={(e) => setDraft({ ...draft, assignee_id: e.target.value })}>
            <option value="">Nobody</option>{people.map((p) => <option key={p.user_id} value={p.user_id}>{p.name || p.email}</option>)}</select></label>
          <label>Tell<select value={draft.alert} onChange={(e) => setDraft({ ...draft, alert: e.target.value })}>
            <option value="">Nobody extra</option>{people.map((p) => <option key={p.user_id} value={p.user_id}>{p.name || p.email}</option>)}</select></label>
        </div>
        <label>Intro<input maxLength={2000} value={draft.description} onChange={(e) => setDraft({ ...draft, description: e.target.value })} /></label>
        <div style={{ display: 'flex', gap: 14 }}>
          <label><input type="checkbox" checked={draft.ask_priority} onChange={(e) => setDraft({ ...draft, ask_priority: e.target.checked })} /> Ask for priority</label>
          <label><input type="checkbox" checked={draft.ask_due} onChange={(e) => setDraft({ ...draft, ask_due: e.target.checked })} /> Ask for a date</label>
        </div>
        {qs.map((q, i) => (
          <div key={i} style={{ display: 'flex', flexWrap: 'wrap', gap: 6, alignItems: 'end' }}>
            <label>Question<input maxLength={120} value={q.label} onChange={(e) => setQ(i, { label: e.target.value })} /></label>
            <label>Answer is<select value={q.type} onChange={(e) => setQ(i, { type: e.target.value as Q['type'] })}>
              <option value="text">Text</option><option value="number">Number</option><option value="dropdown">Dropdown</option></select></label>
            {q.type === 'dropdown' && <label>Options (comma separated)<input value={q.options} onChange={(e) => setQ(i, { options: e.target.value })} /></label>}
            <label><input type="checkbox" checked={q.required} onChange={(e) => setQ(i, { required: e.target.checked })} /> Required</label>
            <button type="button" className="ghost always" onClick={() => setQs(qs.filter((_, n) => n !== i))}>Remove question</button>
          </div>
        ))}
        <div style={{ display: 'flex', gap: 8 }}>
          <button type="button" className="ghost always" disabled={qs.length >= 15} onClick={() => setQs([...qs, { label: '', type: 'text', required: false, options: '' }])}>Add a question</button>
          <button type="submit" disabled={busy}>Create form</button>
        </div>
      </form>
      {!forms ? (error ? null : <SkeletonTable rows={2} columns={3} />) : forms.length === 0 ? (
        <div className="card"><EmptyState compact icon="inbox" title="No forms yet" line="A form turns what people send you into tasks on this project." /></div>
      ) : forms.map((f) => (
        <article key={f.id} className="card" style={{ padding: 12, display: 'grid', gap: 6 }}>
          <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
            <strong>{f.name}</strong>
            <span className="muted">{f.mode === 'public' ? 'Public link' : 'Team only'} · {f.enabled ? 'On' : 'Off'} · {f.submission_count} received</span>
          </div>
          {f.mode === 'public' && f.token && <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', alignItems: 'center' }}>
            <input readOnly aria-label="Public link" value={link(f)} style={{ flex: '1 1 260px' }} onFocus={(e) => e.target.select()} />
            <button type="button" className="ghost always" onClick={() => navigator.clipboard?.writeText(link(f)).then(() => toast.success('Link copied'))}>Copy</button>
            <button type="button" className="ghost always" disabled={busy}
              onClick={() => window.confirm('The old link stops working. Make a new one?') && patch(f, { new_link: true }, 'New link made')}>New link</button>
          </div>}
          <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
            <button type="button" className="ghost always" disabled={busy} onClick={() => patch(f, { enabled: !f.enabled }, f.enabled ? 'Form switched off' : 'Form switched on')}>{f.enabled ? 'Switch off' : 'Switch on'}</button>
            <button type="button" className="ghost always" onClick={() => showLog(f)} aria-expanded={log?.id === f.id}>Submissions</button>
            <button type="button" className="ghost always" disabled={busy}
              onClick={() => window.confirm(`Delete "${f.name}"? Its link stops working. Tasks already made stay.`) && act(() => api.delete(`/api/projects/forms/${f.id}`), 'Form deleted')}>Delete</button>
          </div>
          {log?.id === f.id && (log.rows.length === 0 ? <p className="muted">Nothing received yet.</p> : (
            <ul style={{ margin: 0, paddingLeft: 18 }}>{log.rows.map((r) => <li key={r.id}>{formatDate(r.created_at)} · {r.task_title || 'Task removed'} · {r.submitter || 'Team member'} ({r.via === 'public' ? 'public link' : 'inside the app'})</li>)}</ul>))}
        </article>
      ))}
    </div>
  );
}
