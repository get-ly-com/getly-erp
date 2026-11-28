import { FormEvent, useCallback, useEffect, useState } from 'react';
import PlatformFailureFeed from '@/components/PlatformFailureFeed';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { INCIDENT_IMPACT, INCIDENT_STATUS, Incident, statusApi } from '@/lib/help';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/access.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Platform admin: post and update incidents on the public status page (/status, migration 892). Check results come
// from the database's own 5-minute job and cannot be edited here.
type Form = { id?: string | null; title: string; impact: string; components: string[]; status: string; message: string };
const BLANK: Form = { title: '', impact: 'minor', components: [], status: 'investigating', message: '' };
const when = (iso: string) => new Date(iso).toLocaleString();

export default function PlatformStatusAdmin() {
  const [data, setData] = useState<{ components: { key: string; name: string }[]; incidents: Incident[]; last_check: string | null; cron: boolean } | null>(null);
  const [form, setForm] = useState<Form | null>(null);
  const { busy, run } = useSubmit();
  const load = useCallback(() => statusApi.admin().then(setData).catch((err) => toast.error(err.message)), []);
  useEffect(() => { load(); }, [load]);

  const act = (action: () => Promise<unknown>, done: string) => run(async () => {
    try { await action(); toast.success(done); await load(); } catch (err: any) { toast.error(err.message); }
  });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    act(async () => { await statusApi.saveIncident(form); setForm(null); }, form.id ? 'Update posted' : 'Incident posted');
  };

  if (!data) return <Skeleton width="100%" height={160} />;
  const names: Record<string, string> = {};
  data.components.forEach((c) => { names[c.key] = c.name; });
  const toggle = (key: string) => form && setForm({ ...form, components: form.components.includes(key) ? form.components.filter((k) => k !== key) : [...form.components, key] });

  return (
    <div className="stack">
      <div className="card">
        <div className={a.section}>
          <h2>Status page</h2>
          <p className="muted" style={{ margin: 0 }}>
            Health checks {data.cron ? 'run every 5 minutes' : <strong>are not scheduled</strong>}.
            {' '}{data.last_check ? `Last result ${when(data.last_check)}.` : 'No results yet.'}
            {' '}Anyone can see the page at <a href="/status" target="_blank" rel="noopener noreferrer">/status</a>. Incidents you post show there straight away. An incident also opens by itself when a component fails 3 checks in a row, and resolves after 2 passing checks.
          </p>
          {!form && <div><button className="primary" onClick={() => setForm({ ...BLANK })}>Post an incident</button></div>}
        </div>
      </div>

      {form && (
        <form className="card" onSubmit={submit}>
          <div className={a.section}>
            <h2>{form.id ? `Update “${form.title}”` : 'New incident'}</h2>
            <div className={a.row}>
              <label>Title<input required minLength={3} maxLength={160} value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} placeholder="Slow invoice pages" /></label>
              <label>Impact
                <select value={form.impact} onChange={(e) => setForm({ ...form, impact: e.target.value })}>
                  {Object.entries(INCIDENT_IMPACT).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                </select>
              </label>
              <label>Status
                <select value={form.status} onChange={(e) => setForm({ ...form, status: e.target.value })}>
                  {Object.entries(INCIDENT_STATUS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                </select>
              </label>
            </div>
            <fieldset style={{ border: 0, padding: 0, margin: 0, display: 'flex', gap: 14, flexWrap: 'wrap' }}>
              <legend className="muted small">Affects</legend>
              {data.components.map((c) => (
                <label key={c.key} className="checkbox"><input type="checkbox" checked={form.components.includes(c.key)} onChange={() => toggle(c.key)} /> {c.name}</label>
              ))}
            </fieldset>
            <label>{form.id ? 'Update (needed when the status changes)' : 'First update'}
              <textarea rows={4} maxLength={4000} required={!form.id} value={form.message} onChange={(e) => setForm({ ...form, message: e.target.value })}
                placeholder="What people are seeing, what we are doing, and when we will update next." />
            </label>
            <div style={{ display: 'flex', gap: 8 }}>
              <button className="primary" disabled={busy}>{form.id ? 'Post update' : 'Post incident'}</button>
              <button type="button" className="ghost" onClick={() => setForm(null)}>Cancel</button>
            </div>
          </div>
        </form>
      )}

      <PlatformFailureFeed names={names} />

      <div className="card">
        <div className={a.section}>
          <h2>Incidents</h2>
          {data.incidents.length === 0 && <p className="muted">None posted yet.</p>}
          {data.incidents.map((i) => (
            <div key={i.id} className={a.section} style={{ borderTop: '1px solid var(--border)', paddingTop: 12 }}>
              <div style={{ display: 'flex', gap: 8, alignItems: 'baseline', flexWrap: 'wrap' }}>
                <strong>{i.title}</strong>
                <span className={`badge ${i.status === 'resolved' ? 'approved' : 'rejected'}`}>{INCIDENT_STATUS[i.status]}</span>
                <span className="muted small">{INCIDENT_IMPACT[i.impact]} · {i.components.map((k) => names[k] || k).join(', ') || 'no component'} · started {when(i.started_at)}</span>
              </div>
              <ul style={{ margin: 0, paddingLeft: 18 }}>
                {i.updates.map((u) => (
                  <li key={u.id}>
                    <span className="muted small">{when(u.at)} · {INCIDENT_STATUS[u.status as Incident['status']] || u.status}</span> {u.body}
                    {i.updates.length > 1 && (
                      <button className="small ghost" disabled={busy} aria-label="Delete this update"
                        onClick={async () => (await confirmDialog('Delete this update from the public page?')) && act(() => statusApi.deleteUpdate(u.id), 'Update deleted')}>Delete</button>
                    )}
                  </li>
                ))}
              </ul>
              <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
                <button className="small" disabled={busy} onClick={() => setForm({ id: i.id, title: i.title, impact: i.impact, components: i.components, status: i.status, message: '' })}>Post update</button>
                <button className="small ghost danger" disabled={busy}
                  onClick={async () => (await confirmDialog(`Delete “${i.title}” and all its updates? It disappears from the status page.`)) && act(() => statusApi.deleteIncident(i.id), 'Incident deleted')}>Delete incident</button>
              </div>
            </div>
          ))}
        </div>
      </div>
    </div>
  );
}
