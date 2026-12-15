import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function AuditAlertsPage() {
  return <AppShell><AuditAlerts /></AppShell>;
}

type Rule = { id: string; name: string; table_key: string | null; action: string | null; field: string | null; enabled: boolean; hits_30d: number };
type Alert = { id: string; rule_name: string; why: string; audit_id: string; user_email: string | null; created_at: string; seen_at: string | null };
type Alerts = { unseen: number; rows: Alert[] };
type Table = { key: string; table: string };
type Draft = { id: string | null; name: string; table_key: string; action: string; field: string; enabled: boolean };

const BLANK: Draft = { id: null, name: '', table_key: '', action: '', field: '', enabled: true };
const ACTION: Record<string, string> = { insert: 'Added', update: 'Changed', delete: 'Deleted' };
const nice = (k: string) => { const t = k.replace(/_/g, ' '); return t.charAt(0).toUpperCase() + t.slice(1); };
const when = (v: string) => new Date(v.replace(' ', 'T')).toLocaleString('en-US', { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' });

function AuditAlerts() {
  const account = useAccount();
  const allowed = !!account?.isManager;
  const [rules, setRules] = useState<Rule[] | null>(null);
  const [alerts, setAlerts] = useState<Alerts | null>(null);
  const [tables, setTables] = useState<Table[]>([]);
  const [unseenOnly, setUnseenOnly] = useState(true);
  const [draft, setDraft] = useState<Draft | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const [r, a, o] = await Promise.all([
        rpc<Rule[]>('accounting', 'audit_alert_rules_list'),
        rpc<Alerts>('accounting', 'audit_alerts_list', { p_unseen_only: unseenOnly, p_limit: 200 }),
        rpc<{ tables: Table[] }>('accounting', 'audit_trail_options')
      ]);
      setRules(r); setAlerts(a); setTables(o.tables || []); setError('');
    } catch (err: any) { setError(err.message); }
  }, [unseenOnly]);

  useEffect(() => { if (allowed) load(); }, [allowed, load]);

  const act = (fn: () => Promise<unknown>, done: string) => run(async () => {
    try { await fn(); toast.success(done); await load(); } catch (err: any) { toast.error('That did not work', { detail: err.message }); }
  });

  const save = () => {
    if (!draft) return;
    act(async () => {
      await rpc('accounting', 'audit_alert_rule_save', {
        p_id: draft.id, p_name: draft.name, p_table_key: draft.table_key || null, p_action: draft.action || null,
        p_field: draft.field.trim() || null, p_enabled: draft.enabled
      });
      setDraft(null);
    }, draft.id ? 'Alert saved' : 'Alert added');
  };

  const suggest = () => run(async () => {
    try {
      const n = await rpc<number>('accounting', 'audit_alert_suggest');
      toast.success(n ? `${n} suggested alerts added` : 'You already have every suggested alert', { detail: n ? 'They watch bank details, credit limits, roles, prices and deletions.' : undefined });
      await load();
    } catch (err: any) { toast.error('Not added', { detail: err.message }); }
  });

  const remove = async (r: Rule) => {
    if (await confirmDialog(`Delete the alert "${r.name}"? Alerts it already raised stay in the list.`)) {
      act(() => rpc('accounting', 'audit_alert_rule_delete', { p_id: r.id }), 'Alert deleted');
    }
  };

  const head = (
    <div className="page-head">
      <div>
        <h1>Alerts on sensitive changes</h1>
        <p className="muted">Pick the changes you always want to hear about, like a supplier’s bank details or someone’s role. Each match shows here with a plain reason why.</p>
      </div>
      <div className="actions">
        <Link href="/dashboard/setup/audit" className="button ghost">Audit trail</Link>
        <Link href="/dashboard/setup/audit-seal" className="button ghost">Seal and keeping</Link>
        <Link href="/dashboard/setup/audit-timeline" className="button ghost">Person timeline</Link>
      </div>
    </div>
  );

  if (!account) return <div className="stack">{head}<SkeletonTable rows={6} columns={4} /></div>;
  if (!allowed) return <div className="stack">{head}<EmptyState icon="lock" title="Only an owner or admin can set alerts" line="Ask the owner of your company to make you an admin." /></div>;
  if (!rules || !alerts) {
    return <div className="stack">{head}{error ? <ErrorNotice title="Alerts didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={6} columns={4} />}</div>;
  }

  return (
    <div className="stack">
      {head}
      {error && <ErrorNotice title="Alerts didn’t load" message={error} onRetry={load} />}

      <section className="card stack">
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 12, flexWrap: 'wrap' }}>
          <h2 style={{ margin: 0 }}>What happened <span className="badge pending">{alerts.unseen} new</span></h2>
          <span style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
            <label style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
              <input type="checkbox" checked={unseenOnly} onChange={(e) => setUnseenOnly(e.target.checked)} /> New only
            </label>
            <button type="button" className="ghost small" disabled={busy || alerts.unseen === 0}
              onClick={() => act(() => rpc('accounting', 'audit_alerts_seen', { p_id: null }), 'All marked as seen')}>Mark all seen</button>
          </span>
        </div>
        {alerts.rows.length === 0 ? (
          <EmptyState icon="bell" compact title={unseenOnly ? 'Nothing new' : 'No alerts yet'} line="When a watched change happens, it shows here." />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>When</th><th>Alert</th><th>Why?</th><th /></tr></thead>
              <tbody>
                {alerts.rows.map((a) => (
                  <tr key={a.id}>
                    <td style={{ whiteSpace: 'nowrap' }}>{when(a.created_at)}</td>
                    <td><strong>{a.rule_name}</strong>{!a.seen_at && <> <span className="badge pending">New</span></>}</td>
                    <td className="small">{a.why}</td>
                    <td>{!a.seen_at && <button type="button" className="ghost small" disabled={busy}
                      onClick={() => act(() => rpc('accounting', 'audit_alerts_seen', { p_id: a.id }), 'Marked as seen')}>Seen</button>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      <section className="card stack">
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 12, flexWrap: 'wrap' }}>
          <h2 style={{ margin: 0 }}>What to watch</h2>
          <span style={{ display: 'flex', gap: 8 }}>
            <button type="button" className="ghost" disabled={busy} onClick={suggest}>Add suggested alerts</button>
            <button type="button" className="primary" disabled={busy} onClick={() => setDraft({ ...BLANK })}>New alert</button>
          </span>
        </div>

        {draft && (
          <form className="card stack" onSubmit={(e) => { e.preventDefault(); save(); }}
            style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(180px, 1fr))', gap: 10, alignItems: 'end' }}>
            <label>Name
              <input value={draft.name} maxLength={120} required placeholder="Supplier bank details changed" onChange={(e) => setDraft({ ...draft, name: e.target.value })} />
            </label>
            <label>Which records
              <select value={draft.table_key} onChange={(e) => setDraft({ ...draft, table_key: e.target.value })}>
                <option value="">Any record</option>
                {tables.map((t) => <option key={t.key} value={t.key}>{nice(t.table)}</option>)}
              </select>
            </label>
            <label>When they are
              <select value={draft.action} onChange={(e) => setDraft({ ...draft, action: e.target.value })}>
                <option value="">Added, changed or deleted</option>
                <option value="insert">Added</option>
                <option value="update">Changed</option>
                <option value="delete">Deleted</option>
              </select>
            </label>
            <label>Only if this field is involved
              <input value={draft.field} placeholder="for example bank_account" pattern="[a-z_][a-z0-9_]*" onChange={(e) => setDraft({ ...draft, field: e.target.value.toLowerCase() })} />
            </label>
            <label style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
              <input type="checkbox" checked={draft.enabled} onChange={(e) => setDraft({ ...draft, enabled: e.target.checked })} /> On
            </label>
            <div style={{ display: 'flex', gap: 8 }}>
              <button type="submit" className="primary" disabled={busy}>Save</button>
              <button type="button" className="ghost" onClick={() => setDraft(null)}>Cancel</button>
            </div>
          </form>
        )}

        {rules.length === 0 ? (
          <EmptyState icon="bell" compact title="No alerts set up" line="Add the suggested alerts to start, then change them to suit you." />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Alert</th><th>Watches</th><th>Last 30 days</th><th /></tr></thead>
              <tbody>
                {rules.map((r) => (
                  <tr key={r.id}>
                    <td><strong>{r.name}</strong>{!r.enabled && <> <span className="badge">Off</span></>}</td>
                    <td className="small">
                      {r.table_key ? nice(r.table_key.split('.')[1] || r.table_key) : 'Any record'}
                      {' · '}{r.action ? ACTION[r.action] : 'Any change'}
                      {r.field ? ` · ${nice(r.field)}` : ''}
                    </td>
                    <td>{r.hits_30d}</td>
                    <td style={{ whiteSpace: 'nowrap' }}>
                      <button type="button" className="ghost small" disabled={busy}
                        onClick={() => setDraft({ id: r.id, name: r.name, table_key: r.table_key || '', action: r.action || '', field: r.field || '', enabled: r.enabled })}>Edit</button>{' '}
                      <button type="button" className="ghost small" disabled={busy} onClick={() => remove(r)}>Delete</button>
                    </td>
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
