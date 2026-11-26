// Setup > Notifications: each person chooses, per kind of alert, whether it shows in the app and
// whether it comes by email right away or in one daily summary. Saved per company (core.notification_prefs).
import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function NotificationSettings() {
  return <AppShell><Settings /></AppShell>;
}

type EmailMode = 'off' | 'instant' | 'daily';
type Category = { key: string; label: string; hint: string; locked: boolean; in_app: boolean; email: EmailMode; last_30_days: number };
type SentEmail = { id: string; kind: 'instant' | 'digest'; subject: string; status: string; items: number; created_at: string; sent_at: string | null };
type Prefs = {
  categories: Category[];
  digest_hour: number;
  time_zone: string;
  last_digest_on: string | null;
  email_address: string | null;
  email_connected: boolean;
  recent_emails: SentEmail[];
  waiting_for_digest: number;
};

const EMAIL_LABELS: Record<EmailMode, string> = { off: 'No email', instant: 'Right away', daily: 'Daily summary' };
const STATUS_LABELS: Record<string, string> = { queued: 'Waiting to send', sending: 'Sending', sent: 'Sent', failed: 'Didn’t send', skipped: 'Not sent' };
const HOURS = Array.from({ length: 24 }, (_, h) => h);
const hourLabel = (h: number) => new Date(2000, 0, 1, h).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
const browserZone = () => {
  try { return Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC'; } catch { return 'UTC'; }
};

function Settings() {
  const account = useAccount();
  const [data, setData] = useState<Prefs | null>(null);
  const [draft, setDraft] = useState<Category[]>([]);
  const [hour, setHour] = useState(8);
  const [zone, setZone] = useState('UTC');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const take = (d: Prefs) => {
    setData(d);
    setDraft(d.categories);
    setHour(d.digest_hour);
    setZone(d.time_zone);
  };

  const load = useCallback(async () => {
    try {
      take(await rpc<Prefs>('core', 'notification_prefs_get'));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { if (account) load(); }, [account?.tenantId, load]);

  const dirty = useMemo(() => {
    if (!data) return false;
    if (hour !== data.digest_hour || zone !== data.time_zone) return true;
    return draft.some((c, i) => c.in_app !== data.categories[i]?.in_app || c.email !== data.categories[i]?.email);
  }, [data, draft, hour, zone]);
  const usesDigest = draft.some((c) => c.email === 'daily');
  const usesEmail = draft.some((c) => c.email !== 'off');

  const change = (key: string, patch: Partial<Category>) => setDraft((list) => list.map((c) => (c.key === key ? { ...c, ...patch } : c)));
  const setAll = (patch: Partial<Category>) => setDraft((list) => list.map((c) => ({ ...c, ...patch, in_app: c.locked ? true : (patch.in_app ?? c.in_app) })));

  const save = () => run(async () => {
    try {
      const saved = await rpc<Prefs>('core', 'notification_prefs_save', {
        p_data: { prefs: draft.map((c) => ({ category: c.key, in_app: c.in_app, email: c.email })), digest_hour: hour, time_zone: zone }
      });
      take(saved);
      toast.success('Your notification choices are saved');
    } catch (err: any) {
      toast.error('That didn’t save', { detail: err.message });
    }
  });

  const reset = () => run(async () => {
    if (!(await confirmDialog('Go back to the standard settings? Every alert will show in the app and no emails will be sent.'))) return;
    try {
      take(await rpc<Prefs>('core', 'notification_prefs_reset'));
      toast.success('Back to the standard settings');
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Notifications</h1>
        <p className="muted">Choose which alerts show in the app and which ones reach you by email. These choices are just for you, in this company.</p>
      </div>
      <div className="actions"><Link href="/dashboard/setup" className="button ghost">Back to setup</Link></div>
    </div>
  );

  if (!data) {
    return (
      <div className="stack">
        {head}
        {error ? <ErrorNotice title="Your settings didn’t load" message={error} onRetry={load} /> : <div role="status" aria-label="Loading"><SkeletonTable rows={8} columns={3} /></div>}
      </div>
    );
  }

  return (
    <div className="stack">
      {head}

      {usesEmail && !data.email_connected && (
        <div className="card" role="note">
          <strong>Email isn’t sending for this company yet</strong>
          <p className="muted" style={{ margin: '4px 0 0' }}>Your choices are kept and will start working once email is set up. Alerts still show in the app.</p>
        </div>
      )}

      <section className="card stack">
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center', justifyContent: 'space-between' }}>
          <div>
            <h3 style={{ margin: 0 }}>What you hear about</h3>
            <p className="muted small" style={{ margin: '4px 0 0' }}>Emails go to {data.email_address || 'your sign-in email'}.</p>
          </div>
          <span style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <button type="button" className="ghost small" disabled={busy} onClick={() => setAll({ in_app: true })}>Show all in the app</button>
            <button type="button" className="ghost small" disabled={busy} onClick={() => setAll({ email: 'daily' })}>Email all as a summary</button>
            <button type="button" className="ghost small" disabled={busy} onClick={() => setAll({ email: 'off' })}>No emails</button>
          </span>
        </div>

        <div className="table-wrap">
          <table>
            <thead>
              <tr><th scope="col">Alerts about</th><th scope="col">In the app</th><th scope="col">By email</th></tr>
            </thead>
            <tbody>
              {draft.map((c) => (
                <tr key={c.key}>
                  <td>
                    <strong>{c.label}</strong>
                    <div className="muted small">{c.hint}{c.last_30_days > 0 ? ` · ${c.last_30_days} in the last 30 days` : ''}</div>
                  </td>
                  <td>
                    <label style={{ display: 'flex', gap: 8, alignItems: 'center', fontWeight: 400, whiteSpace: 'nowrap' }}>
                      <input type="checkbox" style={{ width: 'auto' }} checked={c.in_app} disabled={busy || c.locked}
                        onChange={(event) => change(c.key, { in_app: event.target.checked })}
                        aria-label={`Show ${c.label.toLowerCase()} alerts in the app`} />
                      {c.locked ? 'Always on' : c.in_app ? 'On' : 'Off'}
                    </label>
                  </td>
                  <td>
                    <select value={c.email} disabled={busy} onChange={(event) => change(c.key, { email: event.target.value as EmailMode })}
                      aria-label={`Email for ${c.label.toLowerCase()} alerts`} style={{ minWidth: 150 }}>
                      {(Object.keys(EMAIL_LABELS) as EmailMode[]).map((mode) => <option key={mode} value={mode}>{EMAIL_LABELS[mode]}</option>)}
                    </select>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <p className="muted small" style={{ margin: 0 }}>
          Turning an alert off in the app hides new ones of that kind from the bell. If email is on for it, you still get the email.
          Security alerts always show in the app.
        </p>
      </section>

      <section className="card stack">
        <h3 style={{ margin: 0 }}>Daily summary</h3>
        <p className="muted small" style={{ margin: 0 }}>
          {usesDigest
            ? 'One email a day with everything set to “Daily summary”. Nothing is sent on days with no alerts.'
            : 'Set any alert to “Daily summary” to get one email a day instead of many.'}
          {data.waiting_for_digest > 0 ? ` ${data.waiting_for_digest} waiting for the next one.` : ''}
        </p>
        <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap' }}>
          <label style={{ flex: '1 1 180px' }}>
            Send it at
            <select value={hour} disabled={busy} onChange={(event) => setHour(Number(event.target.value))}>
              {HOURS.map((h) => <option key={h} value={h}>{hourLabel(h)}</option>)}
            </select>
          </label>
          <label style={{ flex: '2 1 240px' }}>
            Time zone
            <input value={zone} disabled={busy} maxLength={64} onChange={(event) => setZone(event.target.value)} placeholder="For example Asia/Karachi" />
          </label>
        </div>
        {zone !== browserZone() && (
          <p className="small" style={{ margin: 0 }}>
            <button type="button" className="link always" disabled={busy} onClick={() => setZone(browserZone())}>Use this device’s time zone ({browserZone()})</button>
          </p>
        )}
      </section>

      <div className="form-actions">
        <button type="button" className="primary" disabled={busy || !dirty} onClick={save}>{busy ? 'Saving…' : 'Save'}</button>
        <button type="button" disabled={busy || !dirty} onClick={() => take(data)}>Undo changes</button>
        <button type="button" className="ghost" disabled={busy} onClick={reset}>Back to standard settings</button>
      </div>

      <section className="card">
        <h3 style={{ marginTop: 0 }}>Recent emails</h3>
        {data.recent_emails.length === 0 ? <p className="muted" style={{ margin: 0 }}>No alert emails have been sent to you yet.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th scope="col">When</th><th scope="col">Type</th><th scope="col">Subject</th><th scope="col">Status</th></tr></thead>
              <tbody>
                {data.recent_emails.map((e) => (
                  <tr key={e.id}>
                    <td>{new Date(e.sent_at || e.created_at).toLocaleString()}</td>
                    <td>{e.kind === 'digest' ? `Summary of ${e.items}` : 'Single alert'}</td>
                    <td>{e.subject}</td>
                    <td>{STATUS_LABELS[e.status] || e.status}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
    </div>
  );
}
