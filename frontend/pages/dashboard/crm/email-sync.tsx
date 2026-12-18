import { useCallback, useEffect, useState } from 'react';
import Link from 'next/link';
import AppShell from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { connectApi, post } from '@/lib/connectClient';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Email auto-log (migration 8450): email between your team and known contacts goes on the contact's timeline
// by itself. Off until an owner or admin turns it on. Anyone can keep their own mailbox out.

export default function EmailSync() {
  return <AppShell><EmailSyncApp /></AppShell>;
}

type Box = { provider: string; email: string; can_read: boolean; last_synced_at: string | null; last_logged: number;
  last_error: string | null; opted_out?: boolean };
type Settings = { enabled: boolean; never_log: string[]; can_manage: boolean; opted_out: boolean; logged_7d: number;
  mailboxes: Box[]; team: Box[] };

const PROVIDER: Record<string, string> = { gmail: 'Gmail', outlook: 'Outlook' };
const when = (at: string | null) => (at ? new Date(at).toLocaleString() : 'Not yet');

function state(b: Box) {
  if (!b.can_read) return 'Connected for sending only. Reconnect it with read access to log email.';
  if (b.opted_out) return 'Kept out by its owner';
  if (b.last_error) return `Last sync failed: ${b.last_error}`;
  return b.last_synced_at ? `Logged ${b.last_logged} last time` : 'Waiting for the first sync';
}

function MailboxTable({ rows, empty }: { rows: Box[]; empty: string }) {
  if (!rows.length) return <p className="muted small">{empty}</p>;
  return (
    <table className="table">
      <thead><tr><th>Mailbox</th><th>Last sync</th><th>Status</th></tr></thead>
      <tbody>
        {rows.map((b) => (
          <tr key={`${b.provider}:${b.email}`}>
            <td>{PROVIDER[b.provider] || b.provider} · {b.email}</td>
            <td>{when(b.last_synced_at)}</td>
            <td className={b.last_error ? 'text-danger' : ''}>{state(b)}</td>
          </tr>
        ))}
      </tbody>
    </table>
  );
}

function EmailSyncApp() {
  const [s, setS] = useState<Settings | null>(null);
  const [error, setError] = useState('');
  const [list, setList] = useState('');
  const { busy, run } = useSubmit();

  // Same sign-in as CRM settings, plus the read scope (mode "read" in lib/accountLinks.ts)
  const connectRead = (provider: 'gmail' | 'outlook') => run(async () => {
    try { const { url } = await connectApi<{ url: string }>('start', { provider, mode: 'read' }); window.location.assign(url); }
    catch (err: any) { toast.error('Couldn’t start connecting', { detail: err.message }); }
  });

  const load = useCallback(async () => {
    try {
      const r = await rpc<Settings>('crm', 'email_sync_settings');
      setS(r); setList((r.never_log || []).join('\n')); setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = (enabled: boolean, neverLog: string[]) => run(async () => {
    try {
      const r = await rpc<Settings>('crm', 'save_email_sync', { p_enabled: enabled, p_never_log: neverLog });
      setS(r); setList((r.never_log || []).join('\n'));
      toast.success('Saved');
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  const optOut = (out: boolean) => run(async () => {
    try { setS(await rpc<Settings>('crm', 'set_email_sync_opt_out', { p_out: out })); toast.success(out ? 'Your mailbox is kept out' : 'Your mailbox is back in'); }
    catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  const syncNow = () => run(async () => {
    try {
      const r = await post<any>('/api/crm/email-sync');
      if (r.off) toast.error('Email logging is off for this company');
      else if (r.opted_out) toast.error('You have kept your mailbox out');
      else if (!r.checked) toast.error('No mailbox with read access to sync');
      else toast.success(`Logged ${r.logged} email${r.logged === 1 ? '' : 's'}`, r.errors?.length ? { detail: r.errors.join(' ') } : undefined);
      load();
    } catch (err: any) { toast.error('Sync failed', { detail: err.message }); }
  });

  const forget = () => run(async () => {
    const ok = await confirmDialog('Remove every timeline entry logged from your mailboxes? This can’t be undone.', { confirmLabel: 'Remove' });
    if (!ok) return;
    try { const r = await rpc<any>('crm', 'forget_synced_emails'); toast.success(`Removed ${r.removed}`); load(); }
    catch (err: any) { toast.error('Not removed', { detail: err.message }); }
  });

  const head = (
    <div className="page-head"><div>
      <h1>Email logging</h1>
      <p className="muted">Email between your team and your contacts goes on the contact&apos;s timeline by itself, from Gmail or Outlook. Only the subject, a short preview, who sent it and when are kept, never the whole message.</p>
    </div></div>
  );
  if (error) return <div className="stack"><CrmNav />{head}<ErrorNotice title="Email logging didn’t load" message={error} onRetry={load} /></div>;
  if (!s) return <div className="stack"><CrmNav />{head}<SkeletonTable rows={4} columns={3} /></div>;

  const entries = list.split(/[\n,]+/).map((x) => x.trim()).filter(Boolean);
  return (
    <div className="stack">
      <CrmNav />
      {head}
      <section className="stats">
        <div className="card"><div className="muted small">For this company</div><strong>{s.enabled ? 'On' : 'Off'}</strong></div>
        <div className="card"><div className="muted small">Logged in the last 7 days</div><strong>{s.logged_7d}</strong></div>
      </section>

      <section className="card stack">
        <h3 style={{ margin: 0 }}>Company setting</h3>
        <label className="check">
          <input type="checkbox" checked={s.enabled} disabled={busy || !s.can_manage} onChange={(e) => save(e.target.checked, s.never_log)} />
          Log email with contacts automatically
        </label>
        <p className="muted small" style={{ margin: 0 }}>
          Checks connected mailboxes every 15 minutes. An email is logged when the other person&apos;s address is exactly a contact&apos;s email. Emails sent from the CRM and replies already found are not logged twice.
        </p>
        <label>Never log these addresses or domains (one per line)
          <textarea rows={4} value={list} disabled={busy || !s.can_manage} placeholder={'gmail.com\nlawyer@example.com'}
            onChange={(e) => setList(e.target.value)} />
        </label>
        {s.can_manage
          ? <div><button className="btn" disabled={busy} onClick={() => save(s.enabled, entries)}>Save list</button></div>
          : <p className="muted small" style={{ margin: 0 }}>Only owners and admins can change these.</p>}
      </section>

      <section className="card stack">
        <h3 style={{ margin: 0 }}>Your mailboxes</h3>
        <label className="check">
          <input type="checkbox" checked={s.opted_out} disabled={busy} onChange={(e) => optOut(e.target.checked)} />
          Keep my mailboxes out of email logging
        </label>
        <MailboxTable rows={s.mailboxes} empty="You have no Gmail or Outlook connected." />
        <p className="muted small" style={{ margin: 0 }}>
          Logging needs permission to read your mail. Connecting here asks Google or Microsoft for read access as well as sending.
          To connect for sending only, use <Link href="/dashboard/crm/settings">CRM settings</Link>.
        </p>
        <div className="row" style={{ gap: 8 }}>
          <button className="btn btn-ghost" disabled={busy} onClick={() => connectRead('gmail')}>Connect Gmail with read access</button>
          <button className="btn btn-ghost" disabled={busy} onClick={() => connectRead('outlook')}>Connect Outlook with read access</button>
        </div>
        <div className="row" style={{ gap: 8 }}>
          <button className="btn" disabled={busy || !s.enabled || s.opted_out} onClick={syncNow}>Sync now</button>
          <button className="btn btn-ghost" disabled={busy} onClick={forget}>Remove what was logged from my mailboxes</button>
        </div>
      </section>

      {s.can_manage && (
        <section className="card stack">
          <h3 style={{ margin: 0 }}>Team mailboxes</h3>
          <MailboxTable rows={s.team} empty="Nobody in the company has a mailbox connected yet." />
        </section>
      )}
    </div>
  );
}
