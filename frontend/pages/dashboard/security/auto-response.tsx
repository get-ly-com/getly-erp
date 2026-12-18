import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import SecurityNav from '@/components/SecurityNav';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { PageHead } from '@/components/AccountingKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Automatic responses (migration 8690): what happens on its own when threat watch raises an alert.
// The owner sets the rules; owners and admins see what was done and can undo it.
export default function AutoResponse() {
  return <AppShell><AutoResponseApp /></AppShell>;
}

type ActionKey = 'notify' | 'sign_out' | 'two_step' | 'pause' | 'freeze_exports' | 'remove_role';
type Severity = 'low' | 'medium' | 'high';
type Rule = { id: number | null; alert_rule: string; min_severity: Severity; actions: ActionKey[]; mode: 'trial' | 'live'; enabled: boolean };
type Done = {
  id: number; alert_id: number | null; action: ActionKey; target_email: string | null; mode: 'trial' | 'live';
  outcome: 'done' | 'would_do' | 'skipped' | 'failed' | 'undone'; reason: string | null; created_at: string;
  can_undo: boolean; undone_at: string | null; undone_by: string | null; alert_title: string | null; severity: Severity | null;
};
type Hold = { id: number; kind: 'two_step' | 'freeze_exports' | 'pause'; email: string | null; since: string; action_id: number | null };
type RecentAlert = { id: number; title: string; rule: string; severity: Severity; email: string | null; at: string };
type Overview = {
  can_edit: boolean; settings: { max_per_hour: number; switched_off: boolean };
  rules: Rule[]; actions: Done[]; holds: Hold[]; recent_alerts: RecentAlert[]; used_last_hour: number;
};

const ALERTS: Record<string, string> = {
  any: 'Any alert', new_country: 'Sign-in from a new country', odd_hours: 'Sign-in at an unusual hour',
  impossible_travel: 'Sign-ins too far apart, too fast', failed_logins: 'Many failed sign-ins', bulk_export: 'Large export',
  mass_delete: 'Many deletes', role_grant: 'Access raised', login_rule: 'Login rule broken'
};
const ACTIONS: { key: ActionKey; label: string; line: string }[] = [
  { key: 'notify', label: 'Tell owners and admins', line: 'In-app notice; owners also get an email.' },
  { key: 'sign_out', label: 'Sign them out everywhere', line: 'Ends every session. They can sign in again.' },
  { key: 'two_step', label: 'Ask for a 2-step code', line: 'They must enter a code before using the company again.' },
  { key: 'pause', label: 'Pause the account', line: 'They can not sign in until an owner undoes it. Skipped if they belong to another company.' },
  { key: 'freeze_exports', label: 'Freeze their exports', line: 'Their downloads of company data are stopped until an owner undoes it.' },
  { key: 'remove_role', label: 'Take back the role just given', line: 'Only for "Access raised" alerts.' }
];
const ACTION_LABEL = Object.fromEntries(ACTIONS.map((a) => [a.key, a.label])) as Record<ActionKey, string>;
const SEVERITY: Record<Severity, string> = { high: 'High only', medium: 'Medium or high', low: 'Any severity' };
const OUTCOME: Record<Done['outcome'], { text: string; badge: string }> = {
  done: { text: 'Done', badge: 'paid' }, would_do: { text: 'Would do (trial)', badge: 'due' },
  skipped: { text: 'Skipped', badge: 'draft' }, failed: { text: 'Failed', badge: 'overdue' }, undone: { text: 'Undone', badge: 'draft' }
};
const HOLD: Record<Hold['kind'], string> = { two_step: 'Must enter a 2-step code', freeze_exports: 'Exports frozen', pause: 'Account paused' };
const blank = (): Rule => ({ id: null, alert_rule: 'any', min_severity: 'high', actions: ['notify'], mode: 'trial', enabled: true });

function AutoResponseApp() {
  const account = useAccount();
  const head = (
    <>
      <PageHead title="Automatic responses" line="Choose what happens on its own when threat watch raises an alert. New rules start in trial mode: they only record what they would have done." />
      <SecurityNav />
    </>
  );
  if (!account) return <div className="stack">{head}<SkeletonStats count={3} /></div>;
  if (!account.isManager) {
    return <div className="stack">{head}<EmptyState icon="lock" title="Owners and admins only" line="Ask an owner if you need to see automatic responses." /></div>;
  }
  return <div className="stack">{head}<ManagerView /></div>;
}

function ManagerView() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [draft, setDraft] = useState<Rule | null>(null);
  const [limit, setLimit] = useState(10);
  const { busy, run } = useSubmit();

  const load = useCallback(() => {
    setError('');
    return rpc<Overview>('grc', 'auto_response_overview')
      .then((d) => { setData(d); setLimit(d.settings.max_per_hour); })
      .catch((e) => setError(e.message || 'Automatic responses did not load.'));
  }, []);
  useEffect(() => { load(); }, [load]);

  const act = (label: string, fn: () => Promise<unknown>, done: string) => run(async () => {
    try { await fn(); toast.success(done); await load(); } catch (err: any) { toast.error(label, { detail: err.message }); }
  });
  const saveRule = (rule: Rule) => act('Could not save the rule', () => rpc('grc', 'auto_response_rule_save', {
    p_id: rule.id, p_rule: { alert_rule: rule.alert_rule, min_severity: rule.min_severity, actions: rule.actions, mode: rule.mode, enabled: rule.enabled }
  }).then(() => setDraft(null)), rule.id ? 'Rule saved' : 'Rule added in trial mode');
  const removeRule = (id: number) => act('Could not delete the rule', () => rpc('grc', 'auto_response_rule_delete', { p_id: id }), 'Rule deleted');
  const undo = (id: number) => act('Could not undo', () => rpc('grc', 'auto_response_undo', { p_action: id }), 'Undone');
  const tryOn = (id: number) => act('Could not try the rules', () => rpc('grc', 'auto_response_try', { p_alert: id }), 'Trial results recorded below');
  const saveSettings = (switchedOff: boolean) => act('Could not save', () => rpc('grc', 'auto_response_settings_save', {
    p_max_per_hour: limit, p_switched_off: switchedOff
  }), switchedOff ? 'Automatic responses switched off' : 'Settings saved');

  if (error && !data) return <ErrorNotice title="Automatic responses didn't load" message={error} onRetry={load} />;
  if (!data) return <div role="status" aria-label="Loading automatic responses"><SkeletonStats count={3} /><Skeleton height={200} /></div>;

  const owner = data.can_edit;
  const live = data.rules.filter((r) => r.enabled && r.mode === 'live').length;
  const trialRows = data.actions.filter((a) => a.mode === 'trial');
  const realRows = data.actions.filter((a) => a.mode === 'live');
  return (
    <>
      {data.settings.switched_off && <div className="card" role="alert"><strong>Switched off.</strong> Alerts are still raised, but nothing happens automatically.</div>}
      <div className="stats">
        <div className="card"><div className="stat-label">Live rules</div><div className="stat-value">{live}</div></div>
        <div className="card"><div className="stat-label">Rules in trial</div><div className="stat-value">{data.rules.filter((r) => r.mode === 'trial').length}</div></div>
        <div className="card"><div className="stat-label">Actions in the last hour</div><div className="stat-value">{data.used_last_hour} of {data.settings.max_per_hour}</div></div>
        <div className="card"><div className="stat-label">People on hold now</div><div className="stat-value">{data.holds.length}</div></div>
      </div>

      <section className="card stack" aria-labelledby="ar-rules">
        <h2 id="ar-rules">Rules</h2>
        <p className="muted" style={{ margin: 0 }}>
          With no rules, nothing happens. Owners are never acted on (they are only told), and neither is the last admin.
        </p>
        {!owner && <p className="muted">Only the owner can change rules.</p>}
        {data.rules.length === 0 && !draft ? (
          <EmptyState icon="shield" title="No rules yet" line="Add a rule to choose what happens when an alert comes in." compact />
        ) : (
          <div className="table-wrap"><table>
            <thead><tr><th>When</th><th>Severity</th><th>Then</th><th>Mode</th><th></th></tr></thead>
            <tbody>{data.rules.map((r) => (
              <tr key={r.id}>
                <td>{ALERTS[r.alert_rule] || r.alert_rule}{!r.enabled && <span className="muted"> (off)</span>}</td>
                <td>{SEVERITY[r.min_severity]}</td>
                <td>{r.actions.map((a) => ACTION_LABEL[a] || a).join(', ')}</td>
                <td><span className={`badge ${r.mode === 'live' ? 'paid' : 'due'}`}>{r.mode === 'live' ? 'Live' : 'Trial'}</span></td>
                <td style={{ whiteSpace: 'nowrap' }}>{owner && (
                  <>
                    <button type="button" className="btn small ghost" disabled={busy} onClick={() => setDraft({ ...r })}>Edit</button>{' '}
                    <button type="button" className={`btn small ${r.mode === 'live' ? 'ghost' : 'primary'}`} disabled={busy}
                      onClick={() => saveRule({ ...r, mode: r.mode === 'live' ? 'trial' : 'live' })}>{r.mode === 'live' ? 'Back to trial' : 'Make live'}</button>{' '}
                    <button type="button" className="btn small ghost" disabled={busy} onClick={() => r.id && removeRule(r.id)}>Delete</button>
                  </>
                )}</td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
        {owner && !draft && <div><button type="button" className="btn primary" onClick={() => setDraft(blank())}>Add a rule</button></div>}
        {owner && draft && <RuleForm draft={draft} setDraft={setDraft} busy={busy} onSave={() => saveRule(draft)} />}
      </section>

      <section className="card stack" aria-labelledby="ar-holds">
        <h2 id="ar-holds">People on hold</h2>
        {data.holds.length === 0 ? <p className="muted" style={{ margin: 0 }}>Nobody is on hold.</p> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Who</th><th>Hold</th><th>Since</th><th></th></tr></thead>
            <tbody>{data.holds.map((h) => (
              <tr key={h.id}><td>{h.email || '-'}</td><td>{HOLD[h.kind]}</td><td>{formatDate(h.since)}</td>
                <td>{owner && h.action_id && <button type="button" className="btn small ghost" disabled={busy} onClick={() => undo(h.action_id as number)}>Lift</button>}</td></tr>
            ))}</tbody>
          </table></div>
        )}
      </section>

      <ActionsTable id="ar-done" title="What was done" rows={realRows} owner={owner} busy={busy} onUndo={undo}
        empty="Nothing has been done automatically yet." />
      <ActionsTable id="ar-trial" title="Trial results: what the rules would have done" rows={trialRows} owner={owner} busy={busy} onUndo={undo}
        empty="No trial results yet. They appear when an alert matches a rule in trial mode, or when you try your rules on a past alert below." />

      {owner && (
        <section className="card stack" aria-labelledby="ar-try">
          <h2 id="ar-try">Try your rules on a past alert</h2>
          <p className="muted" style={{ margin: 0 }}>Records what every matching rule would do, as a trial. Nothing is changed.</p>
          {data.recent_alerts.length === 0 ? <p className="muted">No alerts yet.</p> : (
            <div className="table-wrap"><table>
              <thead><tr><th>Alert</th><th>Who</th><th>Severity</th><th>When</th><th></th></tr></thead>
              <tbody>{data.recent_alerts.slice(0, 10).map((a) => (
                <tr key={a.id}><td>{a.title}</td><td>{a.email || '-'}</td><td>{a.severity}</td><td>{formatDate(a.at)}</td>
                  <td><button type="button" className="btn small ghost" disabled={busy || data.rules.length === 0} onClick={() => tryOn(a.id)}>Try rules</button></td></tr>
              ))}</tbody>
            </table></div>
          )}
        </section>
      )}

      <section className="card stack" aria-labelledby="ar-safety">
        <h2 id="ar-safety">Safety limit</h2>
        <fieldset className="stack" disabled={!owner || busy} style={{ border: 0, padding: 0, margin: 0 }}>
          <label className="stack" style={{ gap: 4, maxWidth: 320 }}>
            <span>Most automatic actions per hour (besides notices)</span>
            <input type="number" min={1} max={100} value={limit} onChange={(e) => setLimit(Math.min(100, Math.max(1, Math.floor(Number(e.target.value)) || 1)))} />
          </label>
          <p className="muted" style={{ margin: 0 }}>Above this, actions are skipped and recorded, and owners are told.</p>
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <button type="button" className="btn primary" onClick={() => saveSettings(data.settings.switched_off)}>Save limit</button>
            <button type="button" className="btn ghost" onClick={() => saveSettings(!data.settings.switched_off)}>
              {data.settings.switched_off ? 'Switch back on' : 'Switch everything off'}
            </button>
          </div>
        </fieldset>
      </section>
    </>
  );
}

function RuleForm({ draft, setDraft, busy, onSave }: { draft: Rule; setDraft: (r: Rule | null) => void; busy: boolean; onSave: () => void }) {
  const toggle = (k: ActionKey) => setDraft({ ...draft, actions: draft.actions.includes(k) ? draft.actions.filter((a) => a !== k) : [...draft.actions, k] });
  const roleOnly = draft.alert_rule !== 'role_grant' && draft.alert_rule !== 'any';
  return (
    <fieldset className="card stack" disabled={busy} style={{ margin: 0 }}>
      <legend><strong>{draft.id ? 'Edit rule' : 'New rule'}</strong></legend>
      <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
        <label className="stack" style={{ gap: 4 }}>
          <span>When this alert comes in</span>
          <select value={draft.alert_rule} onChange={(e) => setDraft({ ...draft, alert_rule: e.target.value,
            actions: e.target.value !== 'role_grant' && e.target.value !== 'any' ? draft.actions.filter((a) => a !== 'remove_role') : draft.actions })}>
            {Object.entries(ALERTS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        <label className="stack" style={{ gap: 4 }}>
          <span>Severity</span>
          <select value={draft.min_severity} onChange={(e) => setDraft({ ...draft, min_severity: e.target.value as Severity })}>
            {(Object.keys(SEVERITY) as Severity[]).map((k) => <option key={k} value={k}>{SEVERITY[k]}</option>)}
          </select>
        </label>
      </div>
      <div className="stack" style={{ gap: 6 }}>
        <strong>Then do this to the person</strong>
        {ACTIONS.map((a) => (
          <label key={a.key} style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
            <input type="checkbox" checked={draft.actions.includes(a.key)} disabled={a.key === 'remove_role' && roleOnly} onChange={() => toggle(a.key)} />
            <span>{a.label}<span className="muted"> - {a.line}</span></span>
          </label>
        ))}
      </div>
      <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
        <input type="checkbox" checked={draft.enabled} onChange={(e) => setDraft({ ...draft, enabled: e.target.checked })} /> Rule is on
      </label>
      {!draft.id && <p className="muted" style={{ margin: 0 }}>The rule starts in trial mode. Check its trial results, then make it live.</p>}
      <div style={{ display: 'flex', gap: 8 }}>
        <button type="button" className="btn primary" disabled={draft.actions.length === 0} onClick={onSave}>{draft.id ? 'Save rule' : 'Add rule'}</button>
        <button type="button" className="btn ghost" onClick={() => setDraft(null)}>Cancel</button>
      </div>
    </fieldset>
  );
}

function ActionsTable({ id, title, rows, owner, busy, onUndo, empty }: {
  id: string; title: string; rows: Done[]; owner: boolean; busy: boolean; onUndo: (id: number) => void; empty: string;
}) {
  return (
    <section className="card stack" aria-labelledby={id}>
      <h2 id={id}>{title}</h2>
      {rows.length === 0 ? <p className="muted" style={{ margin: 0 }}>{empty}</p> : (
        <div className="table-wrap"><table>
          <thead><tr><th>When</th><th>Alert</th><th>Who</th><th>Action</th><th>Result</th><th></th></tr></thead>
          <tbody>{rows.map((r) => (
            <tr key={r.id}>
              <td>{formatDate(r.created_at)}</td>
              <td>{r.alert_title || '-'}{r.severity ? <span className="muted"> ({r.severity})</span> : null}</td>
              <td>{r.target_email || '-'}</td>
              <td>{ACTION_LABEL[r.action] || r.action}</td>
              <td><span className={`badge ${OUTCOME[r.outcome].badge}`}>{OUTCOME[r.outcome].text}</span>
                {r.reason && <div className="muted">{r.reason}</div>}
                {r.undone_at && <div className="muted">Undone {formatDate(r.undone_at)}{r.undone_by ? ` by ${r.undone_by}` : ''}</div>}</td>
              <td>{owner && r.can_undo && <button type="button" className="btn small ghost" disabled={busy} onClick={() => onUndo(r.id)}>Undo</button>}</td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
    </section>
  );
}
