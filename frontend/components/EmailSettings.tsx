import { FormEvent, useEffect, useState } from 'react';
import { MERGE_FIELDS } from '@/components/EmailForm';
import Modal from '@/components/Modal';
import { api } from '@/lib/api';
import { rpc } from '@/lib/db';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

const blankTemplate = { name: '', subject: '', body: '' };

export default function EmailSettings() {
  const [status, setStatus] = useState<any>(null);
  const [templates, setTemplates] = useState<any[]>([]);
  const [editing, setEditing] = useState<any>(null);
  const [error, setError] = useState('');

  const load = async () => {
    try {
      const [state, rows] = await Promise.all([api.get('/api/crm/emails/status'), api.get('/api/crm/email-templates')]);
      setStatus(state);
      setTemplates(rows);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const { busy, run: once } = useSubmit();
  const remove = (template: any) => once(async () => {
    if (!(await confirmDialog(`Delete the template ${template.name}?`))) return;
    try {
      await api.delete(`/api/crm/email-templates/${template.id}`);
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <div className="card table-wrap">
      <div className="page-head">
        <h2>Email</h2>
        <button onClick={() => setEditing(blankTemplate)}>New template</button>
      </div>
      {status && (
        <p className="muted">
          {status.configured
            ? `Sending is on. Your company has sent ${status.today} of ${status.day_limit} today and ${status.month} of ${status.month_limit} this month.`
            : "Sending isn't set up yet, so the Send email button can't send. Emails can still be logged on the timeline."}
          {' '}Emails go from your company's name, and replies come to the sender's own address.
        </p>
      )}
      {error && <p className="error">{error}</p>}
      <TrackingSettings />
      <table>
        <thead><tr><th>Template</th><th>Subject</th><th /></tr></thead>
        <tbody>
          {templates.length === 0 && <tr><td colSpan={3} className="empty">No templates yet</td></tr>}
          {templates.map((template) => (
            <tr key={template.id}>
              <td className="wrap">{template.name}</td>
              <td className="wrap">{template.subject}</td>
              <td>
                <div className="row-actions">
                  <button onClick={() => setEditing(template)}>Edit</button>
                  <button disabled={busy} className="danger" onClick={() => remove(template)}>Delete</button>
                </div>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
      {editing && <TemplateForm initial={editing} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}

function TemplateForm({ initial, onClose, onSaved }: { initial: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState(initial);
  const [error, setError] = useState('');
  const set = (field: string, value: string) => setForm({ ...form, [field]: value });

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      const { name, subject, body } = form;
      try {
        if (form.id) await api.put(`/api/crm/email-templates/${form.id}`, { name, subject, body });
        else await api.post('/api/crm/email-templates', { name, subject, body });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={form.id ? `Edit ${initial.name}` : 'New email template'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={100} value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>Subject<input required maxLength={200} value={form.subject} onChange={(e) => set('subject', e.target.value)} /></label>
        </div>
        <label style={{ marginTop: 12 }}>Message<textarea required rows={10} maxLength={20000} value={form.body} onChange={(e) => set('body', e.target.value)} /></label>
        <p className="muted">Fill in from the record: {MERGE_FIELDS.map(({ tag, name }) => `${tag} ${name.toLowerCase()}`).join(', ')}.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button disabled={busy} className="primary">Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// Open, click and reply tracking for CRM email (migration 872). Owners and admins switch it.
const PROVIDER: Record<string, string> = { gmail: 'Gmail', outlook: 'Outlook' };

function TrackingSettings() {
  const [s, setS] = useState<any>(null);
  const { busy, run } = useSubmit();

  useEffect(() => {
    rpc('crm', 'email_tracking_settings').then(setS).catch(() => setS(null));
  }, []);

  const save = (change: Record<string, boolean>) => run(async () => {
    const next = { ...s, ...change };
    try {
      setS(await rpc('crm', 'save_email_tracking', { p_opens: next.track_opens, p_clicks: next.track_clicks, p_replies: next.detect_replies }));
      toast.success('Tracking saved');
    } catch (err: any) {
      toast.error('Not saved', { detail: err.message });
    }
  });

  if (!s) return null;
  const boxes: any[] = s.mailboxes || [];
  return (
    <fieldset style={{ border: 0, padding: 0, margin: '0 0 16px' }}>
      <legend><h3 style={{ margin: '0 0 6px' }}>Tracking</h3></legend>
      <label className="check"><input type="checkbox" checked={!!s.track_opens} disabled={busy || !s.can_manage} onChange={(e) => save({ track_opens: e.target.checked })} />Track opens</label>
      <p className="muted small" style={{ margin: '0 0 8px 26px' }}>Adds a tiny image to each email. Opens are a hint only: Apple Mail Privacy Protection and some company filters load it for every email, and other mail apps block it.</p>
      <label className="check"><input type="checkbox" checked={!!s.track_clicks} disabled={busy || !s.can_manage} onChange={(e) => save({ track_clicks: e.target.checked })} />Track link clicks</label>
      <p className="muted small" style={{ margin: '0 0 8px 26px' }}>Links go through Get-ly first, then straight on. Some spam filters check links before the person sees them, which can show as a click.</p>
      <label className="check"><input type="checkbox" checked={!!s.detect_replies} disabled={busy || !s.can_manage} onChange={(e) => save({ detect_replies: e.target.checked })} />Look for replies</label>
      <p className="muted small" style={{ margin: '0 0 8px 26px' }}>
        A reply goes on the timeline and stops the person&apos;s sequences. Replies are found in the shared inbox (Chat, Email) and in Gmail or Outlook connected with read access.
        {boxes.length === 0 && ' You have no mailbox connected.'}
        {boxes.map((b) => ` ${PROVIDER[b.provider] || b.provider} (${b.email}): ${b.can_read ? (b.last_error ? `last check failed, ${b.last_error}` : b.last_polled_at ? 'checked' : 'ready') : 'connected for sending only, so replies can’t be read yet'}.`).join('')}
        {' '}You can always use Mark replied on a contact.
      </p>
      {!s.can_manage && <p className="muted small" style={{ margin: 0 }}>Only owners and admins can change tracking.</p>}
    </fieldset>
  );
}
