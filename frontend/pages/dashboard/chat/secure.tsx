import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ChatNav, { timeText } from '@/components/ChatNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SecureModal, SecureResult } from '@/components/SecureCompose';
import SecureSettings, { Settings } from '@/components/SecureSettings';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { rpc } from '@/lib/db';

// Secure messages (migration 8790): send a password or key as an encrypted link, and see which links still work.
// The list holds who, when and your reference, never the message: nobody here can read it back.

type Row = {
  id: string; origin: 'staff' | 'portal'; reference: string | null; sender: string; recipient_name: string | null; recipient_email: string | null;
  has_password: boolean; burn: boolean; expires_at: string | null; views: number; first_read_at: string | null; created_at: string;
  ticket: string | null; ticket_number: number | null; state: 'active' | 'read' | 'expired' | 'deleted'; can_delete: boolean;
};
type List = { can_create: boolean; can_manage: boolean; messages: Row[] };

const STATE: Record<Row['state'], [string, string]> = {
  active: ['active', 'Link works'], read: ['', 'Read and deleted'], expired: ['expired', 'Ran out'], deleted: ['expired', 'Deleted']
};

export default function SecureMessagesPage() {
  return <AppShell><SecureMessages /></AppShell>;
}

function SecureMessages() {
  const [list, setList] = useState<List | null>(null);
  const [settings, setSettings] = useState<Settings | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'active' | 'all' | 'settings'>('active');
  const [search, setSearch] = useState('');
  const [adding, setAdding] = useState(false);

  const load = useCallback(async () => {
    try {
      const [rows, saved] = await Promise.all([rpc<List>('chat', 'list_secure_messages'), rpc<Settings>('chat', 'get_secure_settings')]);
      setList(rows);
      setSettings(saved);
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const remove = async (row: Row) => {
    if (!(await confirmDialog('Delete this secure message? The link stops working straight away. This can’t be undone.'))) return;
    try { await rpc('chat', 'delete_secure_message', { p_id: row.id }); toast.success('Message deleted'); } catch (err: any) { toast.error('Could not delete it', { detail: err.message }); }
    load();
  };

  const find = search.trim().toLowerCase();
  const rows = (list?.messages || []).filter((m) => (tab === 'all' || m.state === 'active')
    && (!find || [m.reference, m.sender, m.recipient_name, m.recipient_email].some((v) => v?.toLowerCase().includes(find))));

  return (
    <div className="stack">
      <div className="page-head">
        <div><h1>Secure messages</h1><p className="muted">Send passwords and keys as an encrypted link, so they don’t stay in emails and chats.</p></div>
        {list?.can_create && settings && <button className="primary always" onClick={() => setAdding(true)}>New secure message</button>}
      </div>
      <ChatNav />
      <ErrorNotice title="Secure messages didn’t load" message={error} onRetry={load} />
      <div className="tabs" role="tablist">
        <button role="tab" aria-selected={tab === 'active'} className={tab === 'active' ? 'active' : ''} onClick={() => setTab('active')}>Working links</button>
        <button role="tab" aria-selected={tab === 'all'} className={tab === 'all' ? 'active' : ''} onClick={() => setTab('all')}>All</button>
        {list?.can_manage && <button role="tab" aria-selected={tab === 'settings'} className={tab === 'settings' ? 'active' : ''} onClick={() => setTab('settings')}>Settings</button>}
      </div>
      {tab === 'settings' && settings ? <SecureSettings settings={settings} onSaved={setSettings} /> : (
        <>
          <div className="report-filters">
            <input type="search" aria-label="Search secure messages" placeholder="Search reference, sender or reader" value={search} onChange={(e) => setSearch(e.target.value)} />
          </div>
          {!list ? !error && <SkeletonTable rows={4} columns={6} /> : rows.length === 0 ? (
            <div className="card"><EmptyState icon="lock" title={find ? 'Nothing matches' : tab === 'active' ? 'No working links' : 'No secure messages yet'}
              line={find ? 'Try another word.' : 'Messages you or your customers send show here until they are read, run out or are deleted.'} /></div>
          ) : (
            <div className="card table-wrap"><table>
              <thead><tr><th>Reference</th><th>From</th><th>To</th><th>Sent</th><th>Works until</th><th>Read</th><th>Status</th><th /></tr></thead>
              <tbody>{rows.map((m) => (
                <tr key={m.id}>
                  <td className="wrap" style={{ minWidth: 160 }}>{m.ticket ? <Link href={`/dashboard/chat/tickets?t=${m.ticket}`}>{m.reference}</Link> : m.reference || <span className="muted">None</span>}
                    <div className="muted small">{[m.burn ? 'Read once' : 'Can be read again', m.has_password && 'Password'].filter(Boolean).join(' · ')}</div></td>
                  <td>{m.sender}{m.origin === 'portal' && <div className="muted small">From the portal</div>}</td>
                  <td>{m.recipient_name || m.recipient_email || <span className="muted">Anyone with the link</span>}{m.recipient_name && m.recipient_email && <div className="muted small">{m.recipient_email}</div>}</td>
                  <td>{timeText(m.created_at)}</td>
                  <td>{m.expires_at ? timeText(m.expires_at) : 'No end date'}</td>
                  <td>{m.first_read_at ? <>{timeText(m.first_read_at)}{m.views > 1 && <div className="muted small">{m.views} times</div>}</> : 'Not yet'}</td>
                  <td><span className={`badge ${STATE[m.state][0]}`}>{STATE[m.state][1]}</span></td>
                  <td className="row-actions">{m.state === 'active' && m.can_delete && <button className="small ghost danger" onClick={() => remove(m)}>Delete</button>}</td>
                </tr>
              ))}</tbody>
            </table></div>
          )}
        </>
      )}
      {adding && settings && <NewMessage settings={settings} onClose={() => { setAdding(false); load(); }} />}
    </div>
  );
}

function NewMessage({ settings, onClose }: { settings: Settings; onClose: () => void }) {
  const [form, setForm] = useState({ reference: '', recipient_name: '', recipient_email: '' });
  const set = (field: keyof typeof form, value: string) => setForm((cur) => ({ ...cur, [field]: value }));
  return (
    <SecureModal title="New secure message" onClose={onClose} rules={{ password: settings.require_password ? 'required' : 'choose', expiry: 'choose', burn: 'choose' }}
        defaultDays={settings.default_days} defaultBurn={settings.default_burn} emailFullLink={settings.email_full_link && Boolean(form.recipient_email.trim())}
        send={(payload) => rpc<SecureResult>('chat', 'create_secure_message', { p_data: { ...payload, ...form } })}
        before={(
          <>
            <label>Your reference (optional)
              <input maxLength={200} value={form.reference} onChange={(e) => set('reference', e.target.value)} placeholder="e.g. Hosting login for Acme" />
              <span className="muted small">Only your team sees this. It isn’t encrypted, so don’t put the secret here.</span>
            </label>
            <label>Who is it for? (optional)<input maxLength={120} value={form.recipient_name} onChange={(e) => set('recipient_name', e.target.value)} /></label>
            <label>Their email (optional)
              <input type="email" maxLength={254} value={form.recipient_email} onChange={(e) => set('recipient_email', e.target.value)} />
              <span className="muted small">{settings.email_full_link ? 'We email them the link.' : 'We email them that a message is waiting. You give them the link yourself.'}</span>
            </label>
          </>
        )} />
  );
}
