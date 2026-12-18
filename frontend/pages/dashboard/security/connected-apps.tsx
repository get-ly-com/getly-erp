import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import SecurityNav from '@/components/SecurityNav';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { PageHead } from '@/components/AccountingKit';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

// Connected apps (migration 8700): every outside app, API key, webhook and connection in one list, with a plain
// risk flag. Owners, admins and compliance officers see it; only owners and admins can switch off or mark reviewed.
// The database never sends keys, tokens, settings or full web addresses here, only the destination host.
export default function ConnectedAppsPage() {
  return <AppShell><ConnectedAppsApp /></AppShell>;
}

type Risk = { code: string; level: 'high' | 'medium'; reason: string };
type ConnectedApp = {
  kind: string; ref: string; name: string; what: string; access: string | null; sends_to: string | null;
  added_by: string | null; added_at: string | null; last_used_at: string | null; tracks_use: boolean;
  expires_at: string | null; link: string; can_switch_off: boolean;
  risks: Risk[]; risk: 'high' | 'medium' | 'ok'; reviewed: boolean; reviewed_at: string | null; open: boolean;
};
type ConnectedApps = {
  items: ConnectedApp[];
  summary: { total: number; high: number; medium: number; reviewed: number };
  not_checked: string[]; can_manage: boolean; checked_at: string;
};
type Filter = 'risky' | 'all';

const RISK: Record<ConnectedApp['risk'], { label: string; badge: string }> = {
  high: { label: 'High risk', badge: 'overdue' },
  medium: { label: 'Check this', badge: 'due' },
  ok: { label: 'Looks fine', badge: 'paid' }
};

function lastUsed(app: ConnectedApp) {
  if (!app.tracks_use) return 'Not recorded';
  return app.last_used_at ? formatDate(app.last_used_at) : 'Never';
}

function ConnectedAppsApp() {
  const [data, setData] = useState<ConnectedApps | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState('');
  const [filter, setFilter] = useState<Filter>('risky');

  const load = useCallback(() => {
    setError('');
    return rpc<ConnectedApps>('public', 'connected_apps')
      .then(setData).catch((e) => setError(e.message || 'Connected apps did not load.'));
  }, []);
  useEffect(() => { load(); }, [load]);

  const act = async (app: ConnectedApp, action: () => Promise<unknown>, done: string) => {
    setBusy(`${app.kind}:${app.ref}`);
    try {
      await action();
      toast.success(done, { detail: app.name });
      await load();
    } catch (e: any) {
      toast.error(e.message || 'That did not work. Please try again.');
    } finally {
      setBusy('');
    }
  };

  const switchOff = async (app: ConnectedApp) => {
    if (!(await confirmDialog(`Switch off "${app.name}"? Anything that uses it stops working. This cannot be undone.`))) return;
    await act(app, () => rpc('public', 'connected_app_switch_off', { p_kind: app.kind, p_ref: app.ref }), 'Switched off');
  };
  const markReviewed = (app: ConnectedApp) =>
    act(app, () => rpc('public', 'connected_app_mark_reviewed', { p_kind: app.kind, p_ref: app.ref, p_note: null }), 'Marked as reviewed');

  const shown = useMemo(
    () => (data ? data.items.filter((i) => filter === 'all' || i.risk !== 'ok') : []),
    [data, filter]
  );

  const head = (
    <>
      <PageHead title="Connected apps" line="Every outside app, key and webhook that can reach your data, and which ones need a look." />
      <SecurityNav />
    </>
  );

  if (error && !data) return <div className="stack">{head}<ErrorNotice title="Connected apps didn't load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" role="status" aria-label="Loading connected apps">{head}<SkeletonStats count={4} /><Skeleton height={240} /></div>;

  return (
    <div className="stack">
      {head}
      <div className="stats">
        <div className="card"><div className="stat-label">Connected</div><div className="stat-value">{data.summary.total}</div></div>
        <div className="card"><div className="stat-label">High risk</div><div className="stat-value">{data.summary.high}</div></div>
        <div className="card"><div className="stat-label">To check</div><div className="stat-value">{data.summary.medium}</div></div>
        <div className="card"><div className="stat-label">Reviewed</div><div className="stat-value">{data.summary.reviewed}</div></div>
      </div>

      <section className="card stack" aria-labelledby="capps-list">
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 12, flexWrap: 'wrap' }}>
          <h2 id="capps-list">Apps, keys and webhooks</h2>
          <div role="group" aria-label="Show" style={{ display: 'flex', gap: 8 }}>
            <button className={`small ${filter === 'risky' ? 'primary' : 'ghost'}`} aria-pressed={filter === 'risky'} onClick={() => setFilter('risky')}>Needs a look</button>
            <button className={`small ${filter === 'all' ? 'primary' : 'ghost'}`} aria-pressed={filter === 'all'} onClick={() => setFilter('all')}>Show all</button>
          </div>
        </div>
        <p className="muted">
          We flag anything unused for 90 days, over a year old with no end date, able to reach everything, added by someone who left
          or lost admin, sending to an unknown or unsafe address, keeping a password outside the locked vault, or failing.
          Marking something as reviewed stops the flag until its risks change, for up to 180 days.
        </p>
        {!data.can_manage && <p className="notice">You can see this list. Only owners and admins can switch things off or mark them as reviewed.</p>}
        {shown.length === 0 ? (
          <p className="muted">{filter === 'risky' ? 'Nothing needs a look right now.' : 'No outside apps, keys or webhooks are connected.'}</p>
        ) : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr><th>App</th><th>Can reach</th><th>Added</th><th>Last used</th><th>Risk</th><th><span className="sr-only">Actions</span></th></tr>
              </thead>
              <tbody>
                {shown.map((app) => {
                  const key = `${app.kind}:${app.ref}`;
                  return (
                    <tr key={key}>
                      <td>
                        <strong>{app.name}</strong>
                        <div className="muted">{app.what}{app.sends_to ? ` · sends to ${app.sends_to}` : ''}</div>
                      </td>
                      <td className="muted">{app.access || 'Not recorded'}{app.expires_at ? ` · ends ${formatDate(app.expires_at)}` : ''}</td>
                      <td>
                        {app.added_at ? formatDate(app.added_at) : 'Unknown'}
                        <div className="muted">{app.added_by ? `by ${app.added_by}` : 'by unknown'}</div>
                      </td>
                      <td>{lastUsed(app)}</td>
                      <td>
                        <span className={`badge ${app.reviewed ? 'inactive' : RISK[app.risk].badge}`}>
                          {app.reviewed ? 'Reviewed' : RISK[app.risk].label}
                        </span>
                        {app.risks.length > 0 && (
                          <ul className="muted" style={{ margin: '4px 0 0', paddingLeft: 16 }}>
                            {app.risks.map((r) => <li key={r.code}>{r.reason}</li>)}
                          </ul>
                        )}
                        {app.reviewed && app.reviewed_at && <div className="muted">Reviewed {formatDate(app.reviewed_at)}</div>}
                      </td>
                      <td>
                        <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                          {data.can_manage && app.open && (
                            <button className="small ghost" disabled={busy === key} onClick={() => markReviewed(app)}>Mark reviewed</button>
                          )}
                          {data.can_manage && app.can_switch_off && (
                            <button className="small ghost danger" disabled={busy === key} onClick={() => switchOff(app)}>Switch off</button>
                          )}
                          <Link href={app.link} className="btn small ghost">Settings</Link>
                        </div>
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
        {data.not_checked.length > 0 && (
          <p className="muted">Could not be checked in this workspace: {data.not_checked.join(', ')}.</p>
        )}
        <p className="muted">Checked {formatDate(data.checked_at)}. High-risk items also appear in <Link href="/dashboard/security/anomalies">Threat watch</Link>.</p>
      </section>
    </div>
  );
}
