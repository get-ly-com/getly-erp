import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import SchoolNav from '@/components/SchoolNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Messages to parents: announcements to a class, a year or the whole school (email, text and the parent link),
// and the same-day absence alert setting.
export default function Messages() {
  return <AppShell><MessagesApp /></AppShell>;
}

type Reach = { students: number; guardians: number; emails: number; texts: number };
type Announcement = { id: string; title: string; body: string; audience: 'school' | 'year' | 'class'; year_label: string | null; class: string | null;
  send_email: boolean; send_sms: boolean; in_portal: boolean; students: number; emails: number; texts: number; sent_at: string | null; by: string | null; created_at: string };
type Settings = { absence_alerts: boolean; alert_email: boolean; alert_sms: boolean; absence_note: string | null };
type Data = {
  can_admin: boolean; settings: Settings; sms_mode: string | null; reach: Reach;
  classes: { id: string; name: string; year_label: string | null }[]; years: string[];
  announcements: Announcement[];
  absence_alerts: { contact_id: string; name: string; day: string; sent_at: string; emails: number; texts: number }[];
};

const blank = { audience: 'school', class_id: '', year_label: '', title: '', body: '', send_email: true, send_sms: false, in_portal: true };
const plural = (n: number, one: string, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;
const audienceText = (a: Announcement) => (a.audience === 'school' ? 'Whole school' : a.audience === 'year' ? a.year_label : a.class) || '';

function MessagesApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState(blank);
  const [reach, setReach] = useState<Reach | null>(null);
  const [settings, setSettings] = useState<Settings | null>(null);
  const { busy, run } = useSubmit();

  const load = () => rpc<Data>('learning', 'school_messages').then((d) => { setData(d); setSettings(d.settings); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  // Recount who the message reaches whenever the audience changes
  useEffect(() => {
    if (!data) return;
    if ((form.audience === 'class' && !form.class_id) || (form.audience === 'year' && !form.year_label)) { setReach(null); return; }
    rpc<Reach>('learning', 'school_announcement_preview', { p_data: { audience: form.audience, class_id: form.class_id || null, year_label: form.year_label || null } })
      .then(setReach).catch(() => setReach(null));
  }, [data, form.audience, form.class_id, form.year_label]);

  const send = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      const who = form.audience === 'school' ? 'the whole school' : form.audience === 'year' ? form.year_label : data?.classes.find((c) => c.id === form.class_id)?.name;
      const ways = [form.send_email && 'email', form.send_sms && 'text', form.in_portal && 'the parent link'].filter(Boolean).join(', ');
      if (!(await confirmDialog(`Send "${form.title}" to parents in ${who} by ${ways}? Emails and texts cannot be called back once sent.`))) return;
      try {
        const r = await rpc<{ students: number; emails: number; texts: number }>('learning', 'school_announcement_send', { p_data: form });
        toast.success('Message sent', { detail: `${plural(r.students, 'student')}: ${plural(r.emails, 'email')} and ${plural(r.texts, 'text')} queued.` });
        setForm(blank);
        await load();
      } catch (err: any) { toast.error('Could not send the message', { detail: err.message }); }
    });
  };

  const remove = (a: Announcement) => run(async () => {
    if (!(await confirmDialog(`Take "${a.title}" off the parent link? Emails and texts already sent stay sent.`))) return;
    try { await rpc('learning', 'school_announcement_delete', { p_id: a.id }); toast.success('Message removed'); await load(); }
    catch (err: any) { toast.error('Could not remove the message', { detail: err.message }); }
  });

  const saveSettings = (next: Settings) => run(async () => {
    try {
      const s = await rpc<Settings>('learning', 'school_message_settings_save', { p_data: next });
      setSettings(s);
      toast.success(s.absence_alerts ? 'Absence alerts are on' : 'Absence alerts are off');
    } catch (err: any) { toast.error('Could not save the setting', { detail: err.message }); }
  });

  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head">
        <div>
          <h1>Messages to parents</h1>
          <p className="muted">Send news to a class, a year or the whole school. Parents get it by email or text and see it on their parent link.</p>
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!data ? (error ? null : <SkeletonTable rows={5} columns={3} />) : (
        <>
          {data.reach.guardians === 0 && (
            <p className="notice" role="status">No parents are linked to students yet. Add them under <Link href="/dashboard/school/parents">Parents</Link> so messages have somewhere to go.</p>
          )}

          {data.can_admin && (
            <form className="card stack" onSubmit={send}>
              <h2>New message</h2>
              <div className="form-grid">
                <label>Send to
                  <select value={form.audience} onChange={(e) => setForm({ ...form, audience: e.target.value })}>
                    <option value="school">Whole school</option>
                    <option value="year" disabled={!data.years.length}>A year</option>
                    <option value="class">A class</option>
                  </select>
                </label>
                {form.audience === 'year' && (
                  <label>Year
                    <select required value={form.year_label} onChange={(e) => setForm({ ...form, year_label: e.target.value })}>
                      <option value="">Choose</option>
                      {data.years.map((y) => <option key={y} value={y}>{y}</option>)}
                    </select>
                  </label>
                )}
                {form.audience === 'class' && (
                  <label>Class
                    <select required value={form.class_id} onChange={(e) => setForm({ ...form, class_id: e.target.value })}>
                      <option value="">Choose</option>
                      {data.classes.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
                    </select>
                  </label>
                )}
              </div>
              <label>Title<input required maxLength={200} value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} placeholder="Sports day on Friday" /></label>
              <label>Message<textarea required rows={5} maxLength={5000} value={form.body} onChange={(e) => setForm({ ...form, body: e.target.value })} /></label>
              <div className="actions">
                <label className="check"><input type="checkbox" checked={form.send_email} onChange={(e) => setForm({ ...form, send_email: e.target.checked })} /> Email</label>
                <label className="check"><input type="checkbox" checked={form.send_sms} disabled={!data.sms_mode} onChange={(e) => setForm({ ...form, send_sms: e.target.checked })} /> Text</label>
                <label className="check"><input type="checkbox" checked={form.in_portal} onChange={(e) => setForm({ ...form, in_portal: e.target.checked })} /> Show on the parent link</label>
              </div>
              <p className="muted small" role="status" aria-live="polite">
                {reach ? `Reaches ${plural(reach.students, 'student')} and ${plural(reach.guardians, 'parent')}: ${plural(reach.emails, 'email address', 'email addresses')}, ${plural(reach.texts, 'phone')} agreed to texts.` : 'Choose who the message is for.'}
                {!data.sms_mode ? ' Connect your SMS account under Marketing, SMS to send texts.' : data.sms_mode === 'test' ? ' SMS is in test mode, nothing is really sent.' : ''}
              </p>
              <div className="actions"><button className="primary" disabled={busy || !reach?.students}>{busy ? 'Sending…' : 'Send message'}</button></div>
            </form>
          )}

          <section className="card stack">
            <h2>Same-day absence alert</h2>
            <p className="muted small">When a student is marked absent on today&rsquo;s register, their parents get one message. A student gets at most one alert a day, however often the register is saved.</p>
            {settings && (
              <>
                <label className="check"><input type="checkbox" checked={settings.absence_alerts} disabled={busy || !data.can_admin} onChange={(e) => saveSettings({ ...settings, absence_alerts: e.target.checked })} /> Send an absence alert</label>
                {settings.absence_alerts && (
                  <div className="stack">
                    <div className="actions">
                      <label className="check"><input type="checkbox" checked={settings.alert_email} disabled={busy || !data.can_admin} onChange={(e) => saveSettings({ ...settings, alert_email: e.target.checked })} /> By email</label>
                      <label className="check"><input type="checkbox" checked={settings.alert_sms} disabled={busy || !data.can_admin || !data.sms_mode} onChange={(e) => saveSettings({ ...settings, alert_sms: e.target.checked })} /> By text</label>
                    </div>
                    {data.can_admin && (
                      <form className="form-grid" onSubmit={(e) => { e.preventDefault(); saveSettings(settings); }}>
                        <label>Extra line (optional)<input maxLength={300} value={settings.absence_note || ''} onChange={(e) => setSettings({ ...settings, absence_note: e.target.value })} placeholder="Call the office on 021 1234567" /></label>
                        <div className="actions"><button disabled={busy}>Save</button></div>
                      </form>
                    )}
                  </div>
                )}
              </>
            )}
            {data.absence_alerts.length > 0 && (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Student</th><th>Day</th><th className="num">Emails</th><th className="num">Texts</th></tr></thead>
                  <tbody>{data.absence_alerts.map((a) => (
                    <tr key={`${a.contact_id}-${a.day}`}><td>{a.name}</td><td>{formatDate(a.day)}</td><td className="num">{a.emails}</td><td className="num">{a.texts}</td></tr>
                  ))}</tbody>
                </table>
              </div>
            )}
          </section>

          <section className="card stack">
            <h2>Sent messages</h2>
            {data.announcements.length === 0 ? <EmptyState icon="inbox" title="No messages yet" line="Messages you send show here and on the parent link." compact /> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Message</th><th>To</th><th>Sent</th><th className="num">Emails</th><th className="num">Texts</th>{data.can_admin && <th><span className="sr-only">Actions</span></th>}</tr></thead>
                  <tbody>{data.announcements.map((a) => (
                    <tr key={a.id}>
                      <td><strong>{a.title}</strong><div className="muted small">{a.body.length > 140 ? `${a.body.slice(0, 140)}…` : a.body}</div>{!a.in_portal && <span className="badge pending">Not on parent link</span>}</td>
                      <td>{audienceText(a)}<div className="muted small">{plural(a.students, 'student')}</div></td>
                      <td className="small">{formatDate(a.sent_at || a.created_at)}{a.by ? <div className="muted">{a.by}</div> : null}</td>
                      <td className="num">{a.send_email ? a.emails : '—'}</td>
                      <td className="num">{a.send_sms ? a.texts : '—'}</td>
                      {data.can_admin && <td><button className="ghost" disabled={busy} aria-label={`Remove ${a.title}`} onClick={() => remove(a)}>Remove</button></td>}
                    </tr>
                  ))}</tbody>
                </table>
              </div>
            )}
          </section>
        </>
      )}
    </div>
  );
}
