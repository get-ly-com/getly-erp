import { useState } from 'react';
import { toast } from '@/components/Toast';
import { api, formatDate } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

const STATUS: Record<string, string> = { on_track: 'On track', at_risk: 'At risk', behind: 'Behind', done: 'Done' };
const ERP: Record<string, string> = {
  paid_this_quarter: 'Money received this quarter', new_customers_quarter: 'New customers this quarter',
  open_deals_value: 'Value of open deals', hours_logged_quarter: 'Hours logged this quarter'
};
export const ERP_SOURCES = ERP;

const bar = (pct: number) => (
  <div role="progressbar" aria-valuenow={pct} aria-valuemin={0} aria-valuemax={100} style={{ height: 8, borderRadius: 4, background: 'var(--sunken)', overflow: 'hidden' }}>
    <div style={{ width: `${pct}%`, height: '100%', background: 'var(--accent)' }} />
  </div>
);

export default function ProjectGoalCard({ goal, projects, onChange }: { goal: any; projects: any[]; onChange: () => void }) {
  const [open, setOpen] = useState(false);
  const [history, setHistory] = useState<any[] | null>(null);
  const [note, setNote] = useState('');
  const [value, setValue] = useState('');
  const [keyId, setKeyId] = useState('');
  const [key, setKey] = useState({ name: '', kind: 'manual', ref_id: '', erp_source: 'paid_this_quarter', target_value: '100' });
  const { busy, run } = useSubmit();
  const manual = goal.keys.filter((k: any) => k.kind === 'manual');
  const act = (task: () => Promise<any>, done: string) => run(async () => {
    try { await task(); toast.success(done); setHistory(null); onChange(); } catch (e: any) { toast.error(e.message || 'That did not work'); }
  });
  const toggle = () => {
    setOpen(!open);
    if (!open && !history) api.get(`/api/projects/goals/${goal.id}/history`).then(setHistory).catch(() => setHistory([]));
  };
  const checkIn = (e: React.FormEvent) => {
    e.preventDefault();
    act(async () => { await api.post(`/api/projects/goals/${goal.id}/check-in`, { key_id: keyId || null, value, note }); setNote(''); setValue(''); }, 'Update saved');
  };
  const addKey = (e: React.FormEvent) => {
    e.preventDefault();
    act(async () => {
      await api.post(`/api/projects/goals/${goal.id}/keys`, { name: key.name, kind: key.kind, target_value: Number(key.target_value),
        ref_id: key.kind === 'project' ? key.ref_id : undefined, erp_source: key.kind === 'erp' ? key.erp_source : undefined });
      setKey({ ...key, name: '' });
    }, 'Key result added');
  };
  return (
    <article className="card" style={{ padding: 12, display: 'grid', gap: 8 }}>
      <div style={{ display: 'flex', gap: 8, justifyContent: 'space-between', flexWrap: 'wrap' }}>
        <strong>{goal.name}</strong>
        <span><b>{goal.progress}%</b> · {STATUS[goal.status]}{goal.due_date ? ` · due ${formatDate(goal.due_date)}` : ''}{goal.owner_name ? ` · ${goal.owner_name}` : ''}</span>
      </div>
      {bar(Number(goal.progress))}
      <div><button type="button" className="ghost always" aria-expanded={open} onClick={toggle}>{open ? 'Hide details' : 'Details and updates'}</button></div>
      {open && (
        <div style={{ display: 'grid', gap: 10 }}>
          {goal.keys.length === 0 && <p className="muted">No key results yet. Without them, progress follows the number you update by hand.</p>}
          <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 6 }}>
            {goal.keys.map((k: any) => (
              <li key={k.id}>
                <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8 }}>
                  <span>{k.name} <span className="muted">{k.kind === 'erp' ? `(${ERP[k.erp_source]})` : k.kind === 'manual' ? '' : `(${k.kind})`}</span></span>
                  <span>{k.kind === 'manual' || k.kind === 'erp' ? `${Math.round(k.value * 100) / 100} of ${k.target_value} · ` : ''}{k.progress}%
                    <button type="button" className="ghost always" aria-label={`Remove ${k.name}`} disabled={busy}
                      onClick={() => act(() => api.delete(`/api/projects/goal-keys/${k.id}`), 'Removed')}>Remove</button></span>
                </div>
                {bar(Number(k.progress))}
              </li>
            ))}
          </ul>
          <form onSubmit={addKey} style={{ display: 'flex', flexWrap: 'wrap', gap: 6, alignItems: 'end' }}>
            <label>Key result<input required maxLength={200} value={key.name} onChange={(e) => setKey({ ...key, name: e.target.value })} /></label>
            <label>Follows<select value={key.kind} onChange={(e) => setKey({ ...key, kind: e.target.value })}>
              <option value="manual">A number I update</option><option value="project">Tasks done in a project</option><option value="erp">Real company numbers</option></select></label>
            {key.kind === 'project' && <label>Project<select required value={key.ref_id} onChange={(e) => setKey({ ...key, ref_id: e.target.value })}>
              <option value="">Choose</option>{projects.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>}
            {key.kind === 'erp' && <label>Number<select value={key.erp_source} onChange={(e) => setKey({ ...key, erp_source: e.target.value })}>
              {Object.entries(ERP).map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></label>}
            {(key.kind === 'manual' || key.kind === 'erp') && <label>Target<input type="number" required value={key.target_value} onChange={(e) => setKey({ ...key, target_value: e.target.value })} /></label>}
            <button type="submit" disabled={busy}>Add key result</button>
          </form>
          <form onSubmit={checkIn} style={{ display: 'flex', flexWrap: 'wrap', gap: 6, alignItems: 'end' }}>
            {manual.length > 0 && <label>Update<select value={keyId} onChange={(e) => setKeyId(e.target.value)}><option value="">The goal itself</option>
              {manual.map((k: any) => <option key={k.id} value={k.id}>{k.name}</option>)}</select></label>}
            <label>New number<input type="number" step="any" value={value} onChange={(e) => setValue(e.target.value)} /></label>
            <label style={{ flex: '1 1 200px' }}>Note<input maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="What changed?" /></label>
            <button type="submit" disabled={busy || (!value && !note)}>Save update</button>
          </form>
          <div><b>History</b>
            {!history ? <p className="muted">Loading…</p> : history.length === 0 ? <p className="muted">No updates yet.</p> : (
              <ul style={{ margin: 0, paddingLeft: 18 }}>{history.map((h) => (
                <li key={h.id}>{formatDate(h.created_at)} · {h.progress}%{h.key_name ? ` · ${h.key_name}` : ''}{h.value != null ? ` = ${h.value}` : ''}{h.note ? ` — ${h.note}` : ''}{h.by ? ` (${h.by})` : ''}</li>))}</ul>)}
          </div>
          <div><button type="button" className="ghost always" disabled={busy}
            onClick={() => window.confirm(`Delete the goal "${goal.name}"?`) && act(() => api.delete(`/api/projects/goals/${goal.id}`), 'Goal deleted')}>Delete goal</button></div>
        </div>
      )}
    </article>
  );
}
