import { useEffect, useMemo, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// The expiry is stored as midnight after the chosen day, so the last working day is the day before it
const lastDay = (stored: string | null) => {
  if (!stored) return '';
  const d = new Date(`${String(stored).slice(0, 10)}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() - 1);
  return d.toISOString().slice(0, 10);
};

// "Share with client" on a project (migration 920). A read-only link like onboarding plans (853):
// projects.share_link turns it on, off or makes a new one; projects.client_share_save picks what shows.
export default function ProjectClientShare({ projectId, onClose }: { projectId: string; onClose: () => void }) {
  const [info, setInfo] = useState<any>(null);
  const [opts, setOpts] = useState<any>({ tasks: 'visible', milestones: true, meetings: false, inspections: false, message: '' });
  const [expires, setExpires] = useState('');
  const [visible, setVisible] = useState<string[]>([]);
  const [filter, setFilter] = useState('');
  const { busy, run } = useSubmit();

  const take = (d: any) => {
    setInfo(d);
    setOpts({ ...d.options, message: d.options?.message || '' });
    setExpires(lastDay(d.expires_at));
    setVisible((d.tasks || []).filter((t: any) => t.customer_visible).map((t: any) => t.id));
  };
  useEffect(() => { rpc('projects', 'client_share_get', { p_project: projectId }).then(take).catch((err) => toast.error(err.message)); }, [projectId]);

  const url = info?.share_token && typeof window !== 'undefined' ? `${window.location.origin}/project-view/${info.share_token}` : '';
  const tasks: any[] = info?.tasks || [];
  const shown = useMemo(() => {
    const q = filter.trim().toLowerCase();
    return tasks.filter((t) => !q || t.title.toLowerCase().includes(q) || (t.stage || '').toLowerCase().includes(q));
  }, [tasks, filter]);

  const link = (on: boolean) => run(async () => {
    try {
      await rpc('projects', 'share_link', { p_project: projectId, p_on: on });
      take(await rpc('projects', 'client_share_get', { p_project: projectId }));
      toast.success(on ? (info?.shared ? 'New link made. The old one no longer works.' : 'Link turned on') : 'Link turned off');
    } catch (err: any) { toast.error(err.message); }
  });
  const save = () => run(async () => {
    try {
      take(await rpc('projects', 'client_share_save', {
        p_project: projectId,
        p_data: { options: opts, expires_on: expires || null, ...(opts.tasks === 'visible' ? { visible_tasks: visible } : {}) }
      }));
      toast.success('Client view saved');
    } catch (err: any) { toast.error(err.message); }
  });
  const copy = async () => {
    try { await navigator.clipboard.writeText(url); toast.success('Link copied'); } catch { toast.error('Copy the link from the box'); }
  };
  const toggle = (id: string) => setVisible(visible.includes(id) ? visible.filter((v) => v !== id) : [...visible, id]);

  return (
    <Modal title="Share with client" onClose={onClose}>
      {!info ? <p className="muted">Loading</p> : !info.can_share ? (
        <p>Only the project manager, owners and admins can share this project.</p>
      ) : (
        <div className="stack">
          <p className="muted small" style={{ margin: 0 }}>Your client opens a read-only page with progress and the parts you choose. No login is needed, so share the link only with them.</p>
          {info.shared ? (
            <>
              <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
                <input readOnly value={url} aria-label="Share link" style={{ flex: '1 1 240px' }} onFocus={(e) => e.target.select()} />
                <button type="button" onClick={copy}>Copy</button>
                <a className="button" href={url} target="_blank" rel="noreferrer">Open</a>
              </div>
              {info.expired && <p className="small" style={{ margin: 0, color: 'var(--danger)' }}>This link expired. Pick a new expiry date and save to bring it back.</p>}
              <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
                <button type="button" disabled={busy} onClick={async () => { if ((await confirmDialog('Make a new link? The current one stops working.'))) link(true); }}>New link</button>
                <button type="button" disabled={busy} onClick={async () => { if ((await confirmDialog('Turn the link off? Anyone using it loses access.'))) link(false); }}>Turn off link</button>
              </div>
            </>
          ) : (
            <button type="button" className="primary" disabled={busy} onClick={() => link(true)}>Turn on a share link</button>
          )}

          <fieldset style={{ border: 0, padding: 0, margin: 0 }} className="stack">
            <legend className="small"><b>What the client sees</b></legend>
            <p className="muted small" style={{ margin: 0 }}>Progress, dates and stage counts always show.</p>
            <label>Tasks<select value={opts.tasks} onChange={(e) => setOpts({ ...opts, tasks: e.target.value })}>
              <option value="none">No task list</option>
              <option value="visible">Only tasks I pick</option>
              <option value="all">Every task (titles, stage and dates, no names)</option>
            </select></label>
            <label className="small"><input type="checkbox" checked={!!opts.milestones} onChange={(e) => setOpts({ ...opts, milestones: e.target.checked })} /> Milestones</label>
            <label className="small"><input type="checkbox" checked={!!opts.meetings} onChange={(e) => setOpts({ ...opts, meetings: e.target.checked })} /> Issued meeting minutes marked for the client ({info.meetings_shared})</label>
            <label className="small"><input type="checkbox" checked={!!opts.inspections} onChange={(e) => setOpts({ ...opts, inspections: e.target.checked })} /> Completed inspections marked for the client ({info.inspections_shared})</label>
            <label>Message at the top<textarea rows={2} maxLength={1000} value={opts.message || ''} onChange={(e) => setOpts({ ...opts, message: e.target.value })} placeholder="Weekly update: slab poured, cladding starts Monday." /></label>
            <label>Link works until<input type="date" min={today()} value={expires} onChange={(e) => setExpires(e.target.value)} /></label>
            {!expires && <p className="muted small" style={{ margin: 0 }}>No expiry: the link works until you turn it off.</p>}
            {info.expires_at && !info.expired && <p className="muted small" style={{ margin: 0 }}>Currently works until the end of {formatDate(expires)}.</p>}
          </fieldset>

          {opts.tasks === 'visible' && (
            <fieldset style={{ border: 0, padding: 0, margin: 0 }} className="stack">
              <legend className="small"><b>Tasks to show ({visible.length})</b></legend>
              {tasks.length > 8 && <input type="search" value={filter} onChange={(e) => setFilter(e.target.value)} placeholder="Find a task" aria-label="Find a task" />}
              {tasks.length === 0 ? <p className="muted small">This project has no tasks yet.</p> : (
                <div style={{ maxHeight: 260, overflowY: 'auto', display: 'grid', gap: 4 }}>
                  {shown.map((t) => (
                    <label key={t.id} className="small" style={{ display: 'flex', gap: 8, alignItems: 'baseline' }}>
                      <input type="checkbox" checked={visible.includes(t.id)} onChange={() => toggle(t.id)} />
                      <span style={{ textDecoration: t.done ? 'line-through' : 'none' }}>{t.title}</span>
                      <span className="muted">{t.stage}{t.due_date ? `, ${formatDate(t.due_date)}` : ''}</span>
                    </label>
                  ))}
                </div>
              )}
            </fieldset>
          )}
          <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
            <button type="button" onClick={onClose}>Close</button>
            <button type="button" className="primary" disabled={busy} onClick={save}>Save</button>
          </div>
        </div>
      )}
    </Modal>
  );
}
