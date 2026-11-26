import { useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import ChatNav, { timeText } from '@/components/ChatNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Shared email inbox: email sent to a company address (support@) lands here, the team assigns it,
// sets it open / pending / closed, adds internal notes and replies. Replies are queued and sent
// within a minute when email sending is connected.
export default function EmailInbox() {
  return <AppShell><EmailInboxApp /></AppShell>;
}

const STATUS: Record<string, string> = { open: 'Open', pending: 'Pending', closed: 'Closed' };
const STATUS_BADGE: Record<string, string> = { open: 'open', pending: 'sent', closed: '' };
const SEND: Record<string, string> = { queued: 'Queued to send', sending: 'Sending', sent: 'Sent', failed: 'Not sent' };
const SEND_BADGE: Record<string, string> = { queued: 'pending', sending: 'pending', sent: 'paid', failed: 'rejected' };

function EmailInboxApp() {
  const [data, setData] = useState<any | null>(null);
  const [error, setError] = useState('');
  const [filter, setFilter] = useState('open');
  const [mine, setMine] = useState(false);
  const [search, setSearch] = useState('');
  const [openId, setOpenId] = useState<string | null>(null);
  const [settings, setSettings] = useState(false);

  const load = () => rpc('chat', 'email_inbox').then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  const threads: any[] = data?.threads || [];
  const team: any[] = data?.team || [];
  const nameOf = (id: string | null) => (id ? team.find((m) => m.id === id)?.name || 'Someone' : '');
  const counts = useMemo(() => ({
    open: threads.filter((t) => t.status === 'open').length,
    pending: threads.filter((t) => t.status === 'pending').length,
    closed: threads.filter((t) => t.status === 'closed').length,
    all: threads.length
  }), [threads]);
  const q = search.trim().toLowerCase();
  const shown = threads.filter((t) => (filter === 'all' || t.status === filter)
    && (!mine || t.assignee === data?.me)
    && (!q || `${t.subject} ${t.customer_email} ${t.customer_name || ''} ${t.preview || ''}`.toLowerCase().includes(q)));
  const notSetUp = data && !data.inbox?.last_received_at && !threads.length;

  return (
    <div className="stack">
      <ChatNav />
      <div className="page-head">
        <div>
          <h1>Email inbox</h1>
          <p className="muted">
            Email sent to {data?.inbox?.address || 'your support address'} for the whole team. Assign it, add notes only your team sees, and reply.
          </p>
        </div>
        <div className="row-actions">
          <button onClick={() => setSettings(true)}>Inbox settings</button>
        </div>
      </div>

      {error && <ErrorNotice message={error} onRetry={load} />}
      {data && !data.connected && (
        <div className="card"><p className="muted">Email sending isn’t connected yet, so replies are saved and wait in the queue. They go out as soon as sending is connected.</p></div>
      )}
      {!data ? (error ? null : <SkeletonTable rows={6} columns={4} />) : notSetUp ? (
        <EmptyState
          icon="inbox"
          title="No email yet"
          line="Forward your support address to the inbox webhook, and new email shows up here for the whole team."
          action={{ label: 'Set up the inbox', onClick: () => setSettings(true) }}
        />
      ) : (
        <>
          <div className="row-actions">
            <div className="tabs" role="tablist" aria-label="Email status">
              {(['open', 'pending', 'closed', 'all'] as const).map((key) => (
                <button key={key} type="button" role="tab" aria-selected={filter === key} className={filter === key ? 'active' : ''} onClick={() => setFilter(key)}>
                  {key === 'all' ? 'All' : STATUS[key]} ({counts[key]})
                </button>
              ))}
            </div>
            <label className="check"><input type="checkbox" checked={mine} onChange={(e) => setMine(e.target.checked)} />Assigned to me</label>
            <input type="search" placeholder="Search email" aria-label="Search email" value={search} onChange={(e) => setSearch(e.target.value)} />
          </div>
          {!shown.length ? (
            <EmptyState compact icon="inbox" title={filter === 'open' ? 'Nothing open' : 'No email here'} line="Try another tab or clear the search." tone={filter === 'open' ? 'done' : 'plain'} />
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>From</th><th>Subject</th><th>Assigned to</th><th>Status</th><th>Last email</th></tr></thead>
                <tbody>
                  {shown.map((t) => (
                    <tr key={t.id} onClick={() => setOpenId(t.id)} style={{ cursor: 'pointer' }}>
                      <td>{t.unread ? <strong>{t.customer_name || t.customer_email}</strong> : (t.customer_name || t.customer_email)}{t.customer_name && <div className="muted">{t.customer_email}</div>}</td>
                      <td>
                        <button type="button" className="link" onClick={(e) => { e.stopPropagation(); setOpenId(t.id); }}>{t.subject}</button>
                        <div className="muted">{t.preview}</div>
                        {Number(t.failed) > 0 && <span className="badge rejected">Reply not sent</span>}
                        {Number(t.queued) > 0 && <span className="badge pending">Reply queued</span>}
                      </td>
                      <td>{nameOf(t.assignee) || <span className="muted">Nobody</span>}</td>
                      <td><span className={`badge ${STATUS_BADGE[t.status]}`}>{STATUS[t.status]}</span></td>
                      <td>{timeText(t.last_message_at)} <span className="muted">({t.message_count})</span></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}

      {openId && data && <ThreadView id={openId} team={team} level={data.level} connected={data.connected} onClose={() => setOpenId(null)} onChanged={load} />}
      {settings && data && <InboxSettings data={data} onClose={() => setSettings(false)} onSaved={load} />}
    </div>
  );
}

function ThreadView({ id, team, level, connected, onClose, onChanged }: {
  id: string; team: any[]; level: string; connected: boolean; onClose: () => void; onChanged: () => void;
}) {
  const [thread, setThread] = useState<any | null>(null);
  const [error, setError] = useState('');
  const [mode, setMode] = useState<'reply' | 'note'>('reply');
  const [text, setText] = useState('');
  const [after, setAfter] = useState('pending');
  const { busy, run } = useSubmit();
  const canWrite = level !== 'read';

  const load = () => rpc('chat', 'email_thread', { p_thread: id }).then((d) => { setThread(d); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { load(); }, [id]);

  const act = (fn: string, params: Record<string, unknown>, done: string, detail?: string) => run(async () => {
    try {
      await rpc('chat', fn, { p_thread: id, ...params });
      toast.success(done, detail ? { detail } : undefined);
      await load();
      onChanged();
      return true;
    } catch (err: any) { toast.error('Could not save', { detail: err.message }); return false; }
  });

  const send = async () => {
    if (!text.trim()) return;
    const ok = mode === 'note'
      ? await act('email_note', { p_body: text }, 'Note added', 'Only your team can see it.')
      : await act('email_reply', { p_body: text, p_status: after }, 'Reply queued', connected ? 'It goes out within a minute.' : 'It is saved and goes out once email sending is connected.');
    if (ok) setText('');
  };

  const retry = (messageId: string) => run(async () => {
    try { await rpc('chat', 'email_retry', { p_message: messageId }); toast.success('Queued again'); await load(); onChanged(); }
    catch (err: any) { toast.error('Could not retry', { detail: err.message }); }
  });

  return (
    <Modal title={thread?.subject || 'Email'} onClose={onClose}>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!thread ? (error ? null : <SkeletonTable rows={3} columns={1} />) : (
        <div className="stack">
          <div className="form-grid">
            <label>Status
              <select disabled={!canWrite || busy} value={thread.status} onChange={(e) => act('email_thread_update', { p_status: e.target.value }, `Marked ${STATUS[e.target.value].toLowerCase()}`)}>
                {Object.entries(STATUS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </label>
            <label>Assigned to
              <select disabled={!canWrite || busy} value={thread.assignee || ''}
                onChange={(e) => act('email_thread_update', e.target.value ? { p_assignee: e.target.value } : { p_unassign: true }, e.target.value ? 'Assigned' : 'Unassigned')}>
                <option value="">Nobody</option>
                {team.map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}
              </select>
            </label>
          </div>
          <p className="muted">From {thread.customer_name ? `${thread.customer_name} <${thread.customer_email}>` : thread.customer_email}</p>

          {(thread.messages || []).map((m: any) => (
            <div key={m.id} className="card" style={m.kind === 'note' ? { background: 'var(--warning-bg, #fff8e1)' } : undefined}>
              <div className="row-actions" style={{ justifyContent: 'space-between' }}>
                <strong>
                  {m.kind === 'inbound' && (m.from_name || m.from_address)}
                  {m.kind === 'reply' && `${m.author_name || 'Team'} replied`}
                  {m.kind === 'note' && `Internal note by ${m.author_name || 'Team'}`}
                </strong>
                <span className="muted">
                  {timeText(m.created_at)}
                  {m.kind === 'reply' && <> <span className={`badge ${SEND_BADGE[m.status] || ''}`}>{SEND[m.status] || m.status}</span></>}
                </span>
              </div>
              <div className="wrap" style={{ whiteSpace: 'pre-wrap', marginTop: 8 }}>{m.body}</div>
              <Attachments files={m.attachments} />
              {m.status === 'failed' && (
                <p className="error">{m.error || 'The email service did not accept it.'} {canWrite && <button type="button" disabled={busy} onClick={() => retry(m.id)}>Try again</button>}</p>
              )}
            </div>
          ))}

          {canWrite ? (
            <div className="card">
              <div className="tabs" role="tablist" aria-label="Reply or note">
                <button type="button" role="tab" aria-selected={mode === 'reply'} className={mode === 'reply' ? 'active' : ''} onClick={() => setMode('reply')}>Reply to customer</button>
                <button type="button" role="tab" aria-selected={mode === 'note'} className={mode === 'note' ? 'active' : ''} onClick={() => setMode('note')}>Internal note</button>
              </div>
              <label>{mode === 'reply' ? `Reply to ${thread.customer_email}` : 'Note for your team (the customer never sees it)'}
                <textarea rows={6} maxLength={20000} value={text} onChange={(e) => setText(e.target.value)} />
              </label>
              <div className="form-actions">
                {mode === 'reply' && (
                  <label>After sending
                    <select value={after} onChange={(e) => setAfter(e.target.value)}>
                      <option value="pending">Mark pending (waiting on customer)</option>
                      <option value="open">Keep open</option>
                      <option value="closed">Close</option>
                    </select>
                  </label>
                )}
                <button className="primary" disabled={busy || !text.trim()} onClick={send}>{mode === 'reply' ? 'Send reply' : 'Add note'}</button>
              </div>
            </div>
          ) : <p className="muted">Your role can read the inbox but not reply.</p>}
        </div>
      )}
    </Modal>
  );
}

function InboxSettings({ data, onClose, onSaved }: { data: any; onClose: () => void; onSaved: () => void }) {
  const manage = data.level === 'manage';
  const [form, setForm] = useState({
    address: data.inbox?.address || '', display_name: data.inbox?.display_name || '',
    signature: data.inbox?.signature || '', enabled: data.inbox?.enabled !== false
  });
  const [token, setToken] = useState<string>(data.inbox?.token || '');
  const { busy, run } = useSubmit();
  const origin = typeof window !== 'undefined' ? window.location.origin : 'https://api.get-ly.com';
  const hook = token ? `${origin}/api/inbound/email?token=${token}` : '';

  const save = () => run(async () => {
    try { await rpc('chat', 'email_settings_save', { p_settings: form }); toast.success('Inbox settings saved'); onSaved(); onClose(); }
    catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });
  const rotate = () => run(async () => {
    if (!(await confirmDialog('Make a new webhook address? The old one stops working, so update your mail provider straight away.'))) return;
    try { setToken(await rpc('chat', 'email_new_token')); toast.success('New webhook address made'); onSaved(); }
    catch (err: any) { toast.error('Could not change it', { detail: err.message }); }
  });
  const copy = () => { navigator.clipboard?.writeText(hook).then(() => toast.success('Copied')).catch(() => undefined); };

  return (
    <Modal title="Inbox settings" onClose={onClose}>
      <div className="stack">
        {!manage && <p className="muted">Only owners and admins can change these settings.</p>}
        <div className="form-grid">
          <label>Your support address<input type="email" disabled={!manage} placeholder="support@yourcompany.com" value={form.address} onChange={(e) => setForm({ ...form, address: e.target.value })} /></label>
          <label>Name customers see<input disabled={!manage} maxLength={100} placeholder="e.g. Acme Support" value={form.display_name} onChange={(e) => setForm({ ...form, display_name: e.target.value })} /></label>
        </div>
        <label>Signature added to every reply<textarea rows={3} disabled={!manage} maxLength={2000} value={form.signature} onChange={(e) => setForm({ ...form, signature: e.target.value })} /></label>
        <label className="check"><input type="checkbox" disabled={!manage} checked={form.enabled} onChange={(e) => setForm({ ...form, enabled: e.target.checked })} />Accept new email</label>

        {manage && (
          <div className="card">
            <h3>Connect your support address</h3>
            <p className="muted">
              In your mail provider (Postmark, Resend, or any service that can post email as JSON), set up an inbound rule for your support address
              that posts each email to this webhook. Keep it private: anyone with it can put email in your inbox.
            </p>
            <div className="row-actions">
              <input readOnly aria-label="Webhook address" value={hook} onFocus={(e) => e.target.select()} style={{ flex: 1, minWidth: 0 }} />
              <button type="button" onClick={copy}>Copy</button>
              <button type="button" disabled={busy} onClick={rotate}>Make a new one</button>
            </div>
            <p className="muted">
              Other services can post JSON with from, to, subject, text, message_id and in_reply_to.
              Replies go out from Get-ly’s sending address with “reply to” set to your support address, so answers come back here.
              {data.inbox?.last_received_at ? ` Last email received ${timeText(data.inbox.last_received_at)}.` : ' No email received yet.'}
            </p>
            {!data.connected && <p className="muted">Email sending isn’t connected yet, so replies wait in the queue until it is.</p>}
          </div>
        )}
        <div className="form-actions">
          {manage && <button className="primary" disabled={busy} onClick={save}>Save</button>}
          <button type="button" onClick={onClose}>Close</button>
        </div>
      </div>
    </Modal>
  );
}

const sizeText = (n: number) => (n >= 1048576 ? `${(n / 1048576).toFixed(1)} MB` : `${Math.max(1, Math.round(n / 1024))} KB`);

// Opens the tab first (so the browser doesn't block it), then a 60-second signed link. Storage only signs it for members of this company.
const openAttachment = async (path: string, name: string) => {
  const tab = window.open('', '_blank');
  if (tab) tab.opener = null;
  try {
    const { data, error } = await getSupabase().storage.from('email-attachments').createSignedUrl(path, 60, { download: name });
    if (error || !data?.signedUrl) throw new Error('That file couldn’t be opened. Please try again.');
    if (tab) tab.location.href = data.signedUrl; else window.open(data.signedUrl, '_blank', 'noopener');
  } catch (err: any) {
    tab?.close();
    toast.error('Could not open the file', { detail: err.message });
  }
};

function Attachments({ files }: { files?: any[] }) {
  if (!files?.length) return null;
  return (
    <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: '8px 0 0', gap: 4 }} aria-label="Attachments">
      {files.map((f) => (
        <li key={f.id}>
          {f.stored ? (
            <button type="button" className="link" onClick={() => openAttachment(f.path, f.name)}>{f.name}</button>
          ) : <span>{f.name}</span>}
          <span className="muted"> {f.size ? sizeText(Number(f.size)) : ''}
            {f.skipped ? ` · Not saved: ${f.skipped}` : !f.stored ? ' · The file didn’t arrive' : ''}</span>
        </li>
      ))}
    </ul>
  );
}
