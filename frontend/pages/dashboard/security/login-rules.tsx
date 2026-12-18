import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import SecurityNav from '@/components/SecurityNav';
import Skeleton from '@/components/Skeleton';
import { rpc } from '@/lib/db';

// Login rules (migration 8650): who may sign in from where and when. Owners and admins edit; compliance officers
// can look and test. No rules means everyone can sign in; the owner is never blocked, only alerted.
export default function LoginRules() {
  return <AppShell><LoginRulesApp /></AppShell>;
}

type Action = 'block' | 'alert';

type Rule = {
  id: number;
  name: string;
  enabled: boolean;
  roles: string[] | null;
  countries: string[] | null;
  ip_ranges: string[] | null;
  hours_from: number | null;
  hours_to: number | null;
  days: number[] | null;
  time_zone: string;
  action: Action;
};

type Recent = { id: number; severity: string; email: string | null; what: string; why: string; happened_at: string };

type Data = { can_edit: boolean; rules: Rule[]; roles: string[]; recent: Recent[] };

type Draft = {
  id: number | null;
  name: string;
  enabled: boolean;
  roles: string[];
  countries: string;
  ip_ranges: string;
  useHours: boolean;
  hours_from: number;
  hours_to: number;
  days: number[];
  time_zone: string;
  action: Action;
};

type TestResult = { decision: 'allow' | 'alert' | 'block'; reasons: string[] };

const DAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const HOURS = Array.from({ length: 25 }, (_, h) => h);
const pad = (h: number) => `${String(h).padStart(2, '0')}:00`;
const list = (text: string) => text.split(/[\s,]+/).map((s) => s.trim()).filter(Boolean);
const localZone = () => { try { return Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC'; } catch { return 'UTC'; } };

const blank = (): Draft => ({
  id: null, name: '', enabled: true, roles: [], countries: '', ip_ranges: '', useHours: false,
  hours_from: 8, hours_to: 18, days: [1, 2, 3, 4, 5], time_zone: localZone(), action: 'alert'
});

const toDraft = (r: Rule): Draft => ({
  id: r.id, name: r.name, enabled: r.enabled, roles: r.roles || [], countries: (r.countries || []).join(', '),
  ip_ranges: (r.ip_ranges || []).join(', '), useHours: r.hours_from != null, hours_from: r.hours_from ?? 8,
  hours_to: r.hours_to ?? 18, days: r.days || [1, 2, 3, 4, 5, 6, 7], time_zone: r.time_zone, action: r.action
});

// One plain-English sentence per rule
function describe(r: Rule) {
  const who = r.roles?.length ? `People with the role ${r.roles.join(' or ')}` : 'Everyone';
  const parts: string[] = [];
  if (r.countries?.length) parts.push(`from ${r.countries.join(', ')}`);
  if (r.ip_ranges?.length) parts.push(`from the addresses ${r.ip_ranges.join(', ')}`);
  if (r.hours_from != null && r.hours_to != null) {
    const days = r.days?.length && r.days.length < 7 ? ` on ${r.days.map((d) => DAYS[d - 1]).join(', ')}` : '';
    parts.push(`between ${pad(r.hours_from)} and ${pad(r.hours_to)} (${r.time_zone})${days}`);
  }
  const then = r.action === 'block' ? 'Anyone else is signed straight back out.' : 'Anyone else can still sign in, but you get an alert.';
  return `${who} may only sign in ${parts.join(' and ')}. ${then}`;
}

const DECISION: Record<TestResult['decision'], { label: string; badge: string; line: string }> = {
  allow: { label: 'Allowed', badge: 'active', line: 'This sign-in would go ahead with no alert.' },
  alert: { label: 'Allowed with an alert', badge: 'due', line: 'This sign-in would go ahead, and an alert would appear in Threat watch.' },
  block: { label: 'Blocked', badge: 'overdue', line: 'This person would be signed straight back out and told why.' }
};

function LoginRulesApp() {
  const [data, setData] = useState<Data | null>(null);
  const [failed, setFailed] = useState('');
  const [draft, setDraft] = useState<Draft | null>(null);
  const [saving, setSaving] = useState(false);
  const [formError, setFormError] = useState('');

  const load = async () => setData(await rpc<Data>('grc', 'login_rules_list'));
  const retry = () => { setFailed(''); load().catch((err) => setFailed(err.message || 'Login rules didn’t load.')); };
  useEffect(retry, []);

  if (failed && !data) {
    return (
      <div className="stack">
        <SecurityNav />
        <div className="page-head"><div><h1>Login rules</h1></div></div>
        <ErrorNotice title="Login rules didn't load" message={failed} onRetry={retry} />
      </div>
    );
  }
  if (!data) {
    return <div className="stack" role="status" aria-label="Loading login rules"><Skeleton width={200} height={28} /><Skeleton width="100%" height={160} /></div>;
  }

  const save = async (event: FormEvent) => {
    event.preventDefault();
    if (!draft) return;
    setSaving(true);
    setFormError('');
    try {
      await rpc('grc', 'login_rules_save', {
        p_id: draft.id,
        p_rule: {
          name: draft.name, enabled: draft.enabled, roles: draft.roles, countries: list(draft.countries),
          ip_ranges: list(draft.ip_ranges), hours_from: draft.useHours ? draft.hours_from : null,
          hours_to: draft.useHours ? draft.hours_to : null, days: draft.useHours ? draft.days : [],
          time_zone: draft.time_zone, action: draft.action
        }
      });
      setDraft(null);
      await load();
    } catch (err: any) {
      setFormError(err.message || 'The rule was not saved.');
    } finally {
      setSaving(false);
    }
  };

  const remove = async (rule: Rule) => {
    if (!window.confirm(`Delete the rule "${rule.name}"? People it limited can sign in freely again.`)) return;
    try { await rpc('grc', 'login_rules_delete', { p_id: rule.id }); await load(); }
    catch (err: any) { setFailed(err.message || 'The rule was not deleted.'); }
  };

  const toggle = async (rule: Rule) => {
    try {
      await rpc('grc', 'login_rules_save', { p_id: rule.id, p_rule: { ...rule, enabled: !rule.enabled, days: rule.days || [] } });
      await load();
    } catch (err: any) { setFailed(err.message || 'The rule was not changed.'); }
  };

  return (
    <div className="stack">
      <SecurityNav />
      <div className="page-head">
        <div>
          <h1>Login rules</h1>
          <p className="muted">
            Choose who may sign in, from which countries or office networks, and at what times. With no rules,
            everyone can sign in from anywhere. The company owner is never blocked, so you can’t lock yourself out.
          </p>
        </div>
        {data.can_edit && !draft && <button className="primary" onClick={() => { setFormError(''); setDraft(blank()); }}>Add a rule</button>}
      </div>

      {failed && <ErrorNotice title="Something went wrong" message={failed} onRetry={retry} />}

      {draft && <RuleForm draft={draft} roles={data.roles} saving={saving} error={formError}
        onChange={setDraft} onSave={save} onCancel={() => setDraft(null)} />}

      <section className="card stack">
        <h2>Rules</h2>
        {data.rules.length === 0 ? (
          <EmptyState compact tone="done" icon="check" title="No rules yet: everyone can sign in from anywhere"
            line="Add a rule to keep sign-ins to your countries, your office network or office hours." />
        ) : (
          <table>
            <thead><tr><th>Rule</th><th>What it does</th><th>If broken</th><th>On</th>{data.can_edit && <th />}</tr></thead>
            <tbody>
              {data.rules.map((r) => (
                <tr key={r.id}>
                  <td><strong>{r.name}</strong></td>
                  <td>{describe(r)}</td>
                  <td><span className={`badge ${r.action === 'block' ? 'overdue' : 'due'}`}>{r.action === 'block' ? 'Block' : 'Alert only'}</span></td>
                  <td>{r.enabled ? 'Yes' : 'Paused'}</td>
                  {data.can_edit && (
                    <td style={{ whiteSpace: 'nowrap' }}>
                      <button className="btn ghost" onClick={() => { setFormError(''); setDraft(toDraft(r)); }}>Edit</button>{' '}
                      <button className="btn ghost" onClick={() => toggle(r)}>{r.enabled ? 'Pause' : 'Turn on'}</button>{' '}
                      <button className="btn ghost" onClick={() => remove(r)}>Delete</button>
                    </td>
                  )}
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </section>

      <TestBox roles={data.roles} />

      <section className="card stack">
        <h2>Recent sign-ins that broke a rule</h2>
        {data.recent.length === 0 ? (
          <EmptyState compact tone="done" icon="check" title="None yet" line="Sign-ins that break a rule are listed here and in Threat watch." />
        ) : (
          <table>
            <thead><tr><th>When</th><th>Who</th><th>What happened</th><th>Why</th></tr></thead>
            <tbody>
              {data.recent.map((x) => (
                <tr key={x.id}>
                  <td>{new Date(x.happened_at).toLocaleString()}</td>
                  <td>{x.email || '-'}</td>
                  <td>{x.what}</td>
                  <td className="muted">{x.why}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </section>

      <p className="muted small">
        Good to know: someone using a VPN can appear to be in another country, and an office network address only
        works if your office has a fixed address. Countries come from our hosting provider and are not always right.
      </p>
    </div>
  );
}

type FormProps = {
  draft: Draft;
  roles: string[];
  saving: boolean;
  error: string;
  onChange: (d: Draft) => void;
  onSave: (e: FormEvent) => void;
  onCancel: () => void;
};

function RuleForm({ draft, roles, saving, error, onChange, onSave, onCancel }: FormProps) {
  const set = (patch: Partial<Draft>) => onChange({ ...draft, ...patch });
  const flip = <T,>(items: T[], item: T) => (items.includes(item) ? items.filter((x) => x !== item) : [...items, item]);
  return (
    <form className="card stack" onSubmit={onSave}>
      <h2>{draft.id ? 'Change rule' : 'New rule'}</h2>
      <label>
        Name
        <input required maxLength={120} value={draft.name} placeholder="For example: UAE and UK only"
          onChange={(e) => set({ name: e.target.value })} />
      </label>

      <fieldset>
        <legend>Who it applies to</legend>
        <p className="muted small">Tick none to apply it to everyone. Owners are never blocked, only alerted.</p>
        {roles.map((r) => (
          <label key={r} style={{ display: 'inline-flex', gap: 6, marginRight: 16 }}>
            <input type="checkbox" checked={draft.roles.includes(r)} onChange={() => set({ roles: flip(draft.roles, r) })} /> {r}
          </label>
        ))}
      </fieldset>

      <label>
        Only allow these countries
        <input value={draft.countries} placeholder="Two-letter codes, for example AE, GB (leave empty for any country)"
          onChange={(e) => set({ countries: e.target.value.toUpperCase() })} />
      </label>

      <label>
        Only allow these network addresses
        <input value={draft.ip_ranges} placeholder="Your office address, for example 203.0.113.7 or 203.0.113.0/24 (leave empty for any)"
          onChange={(e) => set({ ip_ranges: e.target.value })} />
      </label>

      <fieldset>
        <legend>
          <label style={{ display: 'inline-flex', gap: 6 }}>
            <input type="checkbox" checked={draft.useHours} onChange={(e) => set({ useHours: e.target.checked })} /> Only allow office hours
          </label>
        </legend>
        {draft.useHours && (
          <div className="stack">
            <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap' }}>
              <label>From
                <select value={draft.hours_from} onChange={(e) => set({ hours_from: Number(e.target.value) })}>
                  {HOURS.slice(0, 24).map((h) => <option key={h} value={h}>{pad(h)}</option>)}
                </select>
              </label>
              <label>To
                <select value={draft.hours_to} onChange={(e) => set({ hours_to: Number(e.target.value) })}>
                  {HOURS.slice(1).map((h) => <option key={h} value={h}>{pad(h)}</option>)}
                </select>
              </label>
              <label>Time zone
                <input value={draft.time_zone} placeholder="For example Asia/Dubai" onChange={(e) => set({ time_zone: e.target.value })} />
              </label>
            </div>
            <div>
              {DAYS.map((d, i) => (
                <label key={d} style={{ display: 'inline-flex', gap: 6, marginRight: 12 }}>
                  <input type="checkbox" checked={draft.days.includes(i + 1)} onChange={() => set({ days: flip(draft.days, i + 1) })} /> {d}
                </label>
              ))}
            </div>
            <p className="muted small">If the end is earlier than the start (for example 22:00 to 06:00), the hours run overnight.</p>
          </div>
        )}
      </fieldset>

      <fieldset>
        <legend>When a sign-in breaks this rule</legend>
        <label style={{ display: 'block' }}>
          <input type="radio" name="action" checked={draft.action === 'alert'} onChange={() => set({ action: 'alert' })} /> Let them in, but alert me
        </label>
        <label style={{ display: 'block' }}>
          <input type="radio" name="action" checked={draft.action === 'block'} onChange={() => set({ action: 'block' })} /> Block them and sign them out
        </label>
        <p className="muted small">Tip: start with “alert me” for a week, check who it catches, then switch to block.</p>
      </fieldset>

      <label style={{ display: 'inline-flex', gap: 6 }}>
        <input type="checkbox" checked={draft.enabled} onChange={(e) => set({ enabled: e.target.checked })} /> Rule is on
      </label>

      {error && <p className="error">{error}</p>}
      <div style={{ display: 'flex', gap: 8 }}>
        <button className="primary" disabled={saving}>{saving ? 'Saving…' : 'Save rule'}</button>
        <button type="button" className="btn ghost" onClick={onCancel}>Cancel</button>
      </div>
    </form>
  );
}

function TestBox({ roles }: { roles: string[] }) {
  const [role, setRole] = useState(roles.includes('admin') ? 'admin' : roles[0] || '');
  const [country, setCountry] = useState('');
  const [ip, setIp] = useState('');
  const [when, setWhen] = useState('');
  const [result, setResult] = useState<TestResult | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  const run = async (event: FormEvent) => {
    event.preventDefault();
    setBusy(true);
    setError('');
    try {
      setResult(await rpc<TestResult>('grc', 'login_rules_test', {
        p_role: role, p_country: country.trim().toUpperCase() || null, p_ip: ip.trim() || null,
        p_at: when ? new Date(when).toISOString() : null
      }));
    } catch (err: any) {
      setResult(null);
      setError(err.message || 'The test did not run.');
    } finally {
      setBusy(false);
    }
  };

  const shown = result ? DECISION[result.decision] : null;
  return (
    <form className="card stack" onSubmit={run}>
      <h2>Test a sign-in</h2>
      <p className="muted small">See what your rules would do, without anyone signing in. Nothing is saved.</p>
      <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap' }}>
        <label>Role
          <select value={role} onChange={(e) => setRole(e.target.value)}>
            {roles.map((r) => <option key={r} value={r}>{r}</option>)}
          </select>
        </label>
        <label>Country
          <input value={country} maxLength={2} placeholder="AE" style={{ width: 80 }} onChange={(e) => setCountry(e.target.value)} />
        </label>
        <label>Network address
          <input value={ip} placeholder="203.0.113.7" onChange={(e) => setIp(e.target.value)} />
        </label>
        <label>When (your time)
          <input type="datetime-local" value={when} onChange={(e) => setWhen(e.target.value)} />
        </label>
      </div>
      <div><button className="primary" disabled={busy}>{busy ? 'Checking…' : 'Check'}</button></div>
      {error && <p className="error">{error}</p>}
      {result && shown && (
        <div aria-live="polite" className="stack">
          <p><span className={`badge ${shown.badge}`}>{shown.label}</span> {shown.line}</p>
          {result.reasons.length > 0 && <ul>{result.reasons.map((r) => <li key={r}>{r}</li>)}</ul>}
        </div>
      )}
    </form>
  );
}
