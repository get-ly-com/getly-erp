import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/people.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Announcements() {
  return <AppShell><AnnouncementsApp /></AppShell>;
}

// A datetime-local value in the viewer's own time
const localInput = (iso?: string) => {
  const d = iso ? new Date(iso) : new Date();
  return new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 16);
};

function AnnouncementsApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [readers, setReaders] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const result = await rpc('hr', 'announcements_list');
      setData(result);
      setError('');
      // Opening the page counts as reading what is shown to you
      result.announcements.filter((a: any) => a.for_me && !a.scheduled && !a.read_at)
        .forEach((a: any) => rpc('hr', 'announcement_mark', { p_announcement: a.id, p_ack: false }).catch(() => undefined));
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const acknowledge = (a: any) => run(async () => {
    try {
      await rpc('hr', 'announcement_mark', { p_announcement: a.id, p_ack: true });
      toast.success('Thanks, noted');
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });
  const remove = async (a: any) => {
    if (!(await confirmDialog(`Delete "${a.title}"? Read receipts go with it.`))) return;
    run(async () => {
      try {
        await rpc('hr', 'announcement_delete', { p_announcement: a.id });
        toast.success('Announcement deleted');
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const showReaders = async (a: any) => {
    try {
      setReaders({ announcement: a, rows: await rpc('hr', 'announcement_readers', { p_announcement: a.id }) });
    } catch (err: any) {
      setError(err.message);
    }
  };

  const manager = data?.is_manager;
  const list = data?.announcements || [];
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Announcements</h1>
          <p className="muted">News for the whole company or one department, with read receipts.</p>
        </div>
        {manager && <button className="primary" onClick={() => setEditing({})}>New announcement</button>}
      </div>
      {error && <ErrorNotice message={error} onRetry={() => load()} />}
      {(() => {
        const toConfirm = list.filter((a: any) => a.require_ack && a.for_me && !a.scheduled && !a.acked_at);
        const lowReads = manager ? list.filter((a: any) => a.require_ack && !a.scheduled && a.audience > 0 && a.acks < a.audience) : [];
        const parts = [toConfirm.length > 0 && `${toConfirm.length} ${toConfirm.length === 1 ? 'announcement asks' : 'announcements ask'} you to confirm you have read ${toConfirm.length === 1 ? 'it' : 'them'}`,
          lowReads.length > 0 && `${lowReads.length} still ${lowReads.length === 1 ? 'has' : 'have'} people who have not confirmed`].filter(Boolean);
        return parts.length > 0 && <p className="notice" role="status"><strong>Needs attention:</strong> {parts.join('; ')}.</p>;
      })()}

      {!data ? <SkeletonTable rows={3} columns={2} /> : list.length === 0 ? (
        <div className="card">
          <EmptyState icon="inbox" title="No announcements yet"
            line={manager ? 'Share news, policy changes or reminders. Ask people to confirm they have read the important ones.' : 'News from HR shows up here.'}
            action={manager ? { label: 'New announcement', onClick: () => setEditing({}) } : undefined} />
        </div>
      ) : list.map((a: any) => (
        <article key={a.id} className="card">
          <div className="page-head" style={{ marginBottom: 8 }}>
            <div>
              <h2 style={{ margin: 0 }}>{a.title}</h2>
              <p className="muted small" style={{ margin: 0 }}>
                {a.author ? `${a.author} · ` : ''}{a.scheduled ? `Goes out ${formatDate(a.publish_at)}` : formatDate(a.publish_at)} · {a.department || 'Everyone'}
              </p>
            </div>
            <div className="row-actions">
              {a.pinned && <span className="badge">Pinned</span>}
              {a.scheduled && <span className="badge new">Scheduled</span>}
              {a.require_ack && a.for_me && !a.scheduled && (a.acked_at
                ? <span className="badge active">You confirmed</span>
                : <button className="small" disabled={busy} aria-label={`I have read ${a.title}`} onClick={() => acknowledge(a)}>I have read this</button>)}
            </div>
          </div>
          {a.body && <p style={{ whiteSpace: 'pre-wrap', margin: 0 }}>{a.body}</p>}
          {manager && (
            <div className="row-actions" style={{ marginTop: 12, justifyContent: 'flex-start' }}>
              <button className="ghost small" aria-label={`Who has read ${a.title}: ${a.reads} of ${a.audience}`} onClick={() => showReaders(a)}>
                Read by {a.reads} of {a.audience}{a.require_ack ? ` · ${a.acks} confirmed` : ''}
              </button>
              <button className="ghost small" aria-label={`Edit ${a.title}`} onClick={() => setEditing(a)}>Edit</button>
              <button className="ghost small danger" aria-label={`Delete ${a.title}`} disabled={busy} onClick={() => remove(a)}>Delete</button>
            </div>
          )}
        </article>
      ))}

      {editing && <AnnouncementForm initial={editing} departments={data?.departments || []} onClose={() => setEditing(null)}
        onSaved={() => { setEditing(null); load(); }} />}
      {readers && (
        <Modal title={`Who has read "${readers.announcement.title}"`} onClose={() => setReaders(null)}>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Person</th><th>Read</th>{readers.announcement.require_ack && <th>Confirmed</th>}</tr></thead>
              <tbody>
                {readers.rows.map((r: any) => (
                  <tr key={r.user_id}>
                    <td>{r.name}</td>
                    <td>{r.read_at ? formatDate(r.read_at) : <span className="muted">Not yet</span>}</td>
                    {readers.announcement.require_ack && <td>{r.acked_at ? formatDate(r.acked_at) : <span className="muted">Not yet</span>}</td>}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <div className="form-actions"><button onClick={() => setReaders(null)}>Close</button></div>
        </Modal>
      )}
    </div>
  );
}

function AnnouncementForm({ initial, departments, onClose, onSaved }: { initial: any; departments: any[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    title: initial.title || '', body: initial.body || '', department_id: initial.department_id || '',
    pinned: Boolean(initial.pinned), require_ack: Boolean(initial.require_ack), publish_at: localInput(initial.publish_at)
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('hr', 'announcement_save', {
          p_announcement: initial.id || null,
          p_data: { ...form, publish_at: form.publish_at ? new Date(form.publish_at).toISOString() : null }
        });
        toast.success(initial.id ? 'Announcement saved' : 'Announcement posted');
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={initial.id ? 'Edit announcement' : 'New announcement'} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Title<input required maxLength={200} value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} /></label>
        <label style={{ marginTop: 12 }}>Message<textarea rows={6} maxLength={20000} value={form.body} onChange={(e) => setForm({ ...form, body: e.target.value })} /></label>
        <div className={s.fields} style={{ marginTop: 12 }}>
          <label>Who sees it
            <select value={form.department_id} onChange={(e) => setForm({ ...form, department_id: e.target.value })}>
              <option value="">Everyone</option>
              {departments.map((d: any) => <option key={d.id} value={d.id}>{d.name}</option>)}
            </select>
          </label>
          <label>Goes out<input type="datetime-local" value={form.publish_at} onChange={(e) => setForm({ ...form, publish_at: e.target.value })} />
            <span className={s.fieldHint}>Pick a later time to schedule it</span></label>
        </div>
        <label className={s.check} style={{ marginTop: 12 }}>
          <input type="checkbox" checked={form.pinned} onChange={(e) => setForm({ ...form, pinned: e.target.checked })} /> Pin to the top
        </label>
        <label className={s.check} style={{ marginTop: 8 }}>
          <input type="checkbox" checked={form.require_ack} onChange={(e) => setForm({ ...form, require_ack: e.target.checked })} /> Ask people to confirm they have read it
        </label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy}>{initial.id ? 'Save' : 'Post'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
