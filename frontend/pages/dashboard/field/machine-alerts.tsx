import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import { useOverview } from '@/components/FieldParts';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/field.module.css';

export default function FieldMachineAlerts() {
  return <AppShell><MachineAlertsApp /></AppShell>;
}

const OPS: Record<string, string> = { '>': 'above', '>=': 'at or above', '<': 'below', '<=': 'at or below', '=': 'equal to' };
const SEVERITY: Record<string, [string, string]> = { critical: ['overdue', 'Urgent'], warning: ['waiting', 'Warning'], info: ['', 'Note'] };
const when = (value: any) => (value ? new Date(value).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : '—');
const cooldownText = (minutes: number) => (minutes === 0 ? 'No quiet time' : minutes % 1440 === 0 ? `${minutes / 1440} day(s)` : minutes % 60 === 0 ? `${minutes / 60} hour(s)` : `${minutes} min`);

// Machine alerts: machines send readings with a device key; rules open a job when a reading crosses a limit
function MachineAlertsApp() {
  const manager = !!useAccount()?.isManager;
  const [tab, setTab] = useState<'alerts' | 'rules' | 'keys'>('alerts');
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');

  const load = async () => {
    try {
      setData(await rpc('field', 'list_machine_alerts'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Machine alerts</h1>
          <p className="muted">Machines send their readings here. When a reading crosses a limit you set, a job is opened and owners are told.</p>
        </div>
      </div>
      <Segmented label="Show" value={tab} onChange={setTab} options={[
        { value: 'alerts', label: 'Recent alerts' }, { value: 'rules', label: 'Rules' }, { value: 'keys', label: 'Device keys' }
      ]} />
      {!data ? (error ? <ErrorNotice message={error} onRetry={() => load()} /> : <SkeletonTable rows={3} columns={5} />) : (
        tab === 'alerts' ? <Alerts data={data} goRules={() => setTab('rules')} />
          : tab === 'rules' ? <Rules data={data} manager={manager} reload={load} />
            : <Keys data={data} manager={manager} reload={load} />
      )}
    </div>
  );
}

function Alerts({ data, goRules }: { data: any; goRules: () => void }) {
  const alerts: any[] = data.alerts || [];
  if (alerts.length === 0) {
    return <div className="card"><EmptyState icon="warn" title="No alerts yet" line="Alerts show here when a machine reading crosses one of your rules." action={{ label: 'Set up rules', onClick: goRules }} /></div>;
  }
  return (
    <section className="card" aria-labelledby="recent">
      <div className="page-head"><h2 id="recent">Last 100 alerts</h2></div>
      <div className="table-wrap">
        <table>
          <thead><tr><th>When</th><th>Machine</th><th>What happened</th><th>How serious</th><th>Job</th></tr></thead>
          <tbody>
            {alerts.map((row) => (
              <tr key={row.id}>
                <td>{when(row.created_at)}</td>
                <td><strong>{row.equipment_name}</strong><div className="muted">{row.customer_name}</div></td>
                <td>{row.message}</td>
                <td><span className={`badge ${SEVERITY[row.severity]?.[0] || ''}`}>{SEVERITY[row.severity]?.[1] || row.severity}</span></td>
                <td>
                  {row.job ? <Link href={`/dashboard/field/jobs/${row.job.id}`}>{row.job.number}</Link> : '—'}
                  {row.outcome === 'job_already_open' && <div className="muted">Job was already open</div>}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </section>
  );
}

function Rules({ data, manager, reload }: { data: any; manager: boolean; reload: () => Promise<void> }) {
  const [editing, setEditing] = useState<any | null>(null);
  const { busy, run } = useSubmit();
  const rules: any[] = data.rules || [];

  const remove = (rule: any) => run(async () => {
    if (!window.confirm(`Delete the rule "${rule.name}"? Past alerts stay in the list.`)) return;
    try {
      await rpc('field', 'delete_alert_rule', { p_id: rule.id });
      toast.success('Rule deleted');
      await reload();
    } catch (err: any) {
      toast.error('The rule wasn’t deleted', { detail: err.message });
    }
  });

  return (
    <section className="card" aria-labelledby="rules">
      <div className="page-head">
        <h2 id="rules">Alert rules</h2>
        {manager && <button className="primary" onClick={() => setEditing({})}>New rule</button>}
      </div>
      {rules.length === 0 ? (
        <EmptyState icon="settings" title="No rules yet" line="A rule says which reading to watch, the limit, and how serious it is. For example: temperature above 8 on every fridge." compact />
      ) : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Rule</th><th>Applies to</th><th>Alert when</th><th className={s.hidePhone}>Quiet time</th><th>Last alert</th>{manager && <th />}</tr></thead>
            <tbody>
              {rules.map((rule) => (
                <tr key={rule.id}>
                  <td><strong>{rule.name}</strong> <span className={`badge ${SEVERITY[rule.severity]?.[0] || ''}`}>{SEVERITY[rule.severity]?.[1]}</span>{!rule.active && <div className="muted">Off</div>}</td>
                  <td>{rule.equipment_id ? rule.equipment_name : `Every ${rule.equipment_kind}`}</td>
                  <td><code>{rule.metric}</code> {OPS[rule.operator]} {Number(rule.threshold).toLocaleString()}</td>
                  <td className={s.hidePhone}>{cooldownText(Number(rule.cooldown_minutes))}</td>
                  <td>{when(rule.last_alert_at)}</td>
                  {manager && <td style={{ whiteSpace: 'nowrap' }}>
                    <button className="small" onClick={() => setEditing(rule)}>Edit</button>{' '}
                    <button className="small" disabled={busy} onClick={() => remove(rule)}>Delete</button>
                  </td>}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {editing && <RuleForm rule={editing} data={data} onClose={() => setEditing(null)} onSaved={reload} />}
    </section>
  );
}

function RuleForm({ rule, data, onClose, onSaved }: { rule: any; data: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const { overview } = useOverview();
  const jobTypes: any[] = (overview as any)?.job_types || [];
  const [scope, setScope] = useState<'kind' | 'unit'>(rule.equipment_id ? 'unit' : 'kind');
  const [form, setForm] = useState({
    name: rule.name || '', equipment_id: rule.equipment_id || '', equipment_kind: rule.equipment_kind || '',
    metric: rule.metric || '', operator: rule.operator || '>', threshold: rule.threshold ?? '',
    severity: rule.severity || 'warning', cooldown_minutes: rule.cooldown_minutes ?? 60, job_type_id: rule.job_type_id || '',
    active: rule.active ?? true
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const payload = { ...form, equipment_id: scope === 'unit' ? form.equipment_id : '', equipment_kind: scope === 'kind' ? form.equipment_kind : '' };
        await rpc('field', 'save_alert_rule', { p_id: rule.id || null, p_data: payload });
        toast.success('Rule saved', { detail: form.name });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={rule.id ? `Edit rule: ${rule.name}` : 'New alert rule'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={120} autoFocus value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="For example: Fridge too warm" /></label>
          <label>Applies to
            <select value={scope} onChange={(e) => setScope(e.target.value as 'kind' | 'unit')}>
              <option value="kind">Every unit of one kind</option><option value="unit">One unit</option>
            </select>
          </label>
          {scope === 'kind' ? (
            <label>Kind of unit
              <input list="unit-kinds" required value={form.equipment_kind} onChange={(e) => set('equipment_kind', e.target.value)} />
              <datalist id="unit-kinds">{(data.kinds || []).map((k: string) => <option key={k} value={k} />)}</datalist>
            </label>
          ) : (
            <label>Unit
              <select required value={form.equipment_id} onChange={(e) => set('equipment_id', e.target.value)}>
                <option value="">Choose a unit</option>
                {(data.equipment || []).map((u: any) => <option key={u.id} value={u.id}>{u.name}{u.serial_number ? ` (${u.serial_number})` : ''}</option>)}
              </select>
            </label>
          )}
          <label>Reading name<input required maxLength={60} pattern="[a-zA-Z0-9_.\-]+" value={form.metric} onChange={(e) => set('metric', e.target.value)} placeholder="For example: temp" /></label>
          <label>Alert when it is
            <select value={form.operator} onChange={(e) => set('operator', e.target.value)}>
              {Object.entries(OPS).map(([op, label]) => <option key={op} value={op}>{label}</option>)}
            </select>
          </label>
          <label>Limit<input type="number" step="any" required value={form.threshold} onChange={(e) => set('threshold', e.target.value)} /></label>
          <label>How serious
            <select value={form.severity} onChange={(e) => set('severity', e.target.value)}>
              <option value="info">Note (normal priority job)</option><option value="warning">Warning (high priority job)</option><option value="critical">Urgent (urgent job)</option>
            </select>
          </label>
          <label>Quiet time after an alert (minutes)<input type="number" min="0" max="43200" value={form.cooldown_minutes} onChange={(e) => set('cooldown_minutes', e.target.value)} /></label>
          <label>Job type for the job
            <select value={form.job_type_id} onChange={(e) => set('job_type_id', e.target.value)}>
              <option value="">None</option>
              {jobTypes.map((jt: any) => <option key={jt.id} value={jt.id}>{jt.name}</option>)}
            </select>
          </label>
        </div>
        <label className="check" style={{ marginTop: 12 }}>
          <input type="checkbox" checked={form.active} onChange={(e) => set('active', e.target.checked)} /> Rule is on
        </label>
        <p className="muted">Only one job is open per rule and unit at a time. During the quiet time, more readings over the limit are saved but do not alert again.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save rule'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function Keys({ data, manager, reload }: { data: any; manager: boolean; reload: () => Promise<void> }) {
  const [name, setName] = useState('');
  const [shown, setShown] = useState<{ name: string; key: string } | null>(null);
  const { busy, run } = useSubmit();
  const keys: any[] = data.keys || [];

  const create = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result = await rpc('field', 'create_device_key', { p_name: name });
        setShown({ name, key: result.key });
        setName('');
        await reload();
      } catch (err: any) {
        toast.error('The key wasn’t made', { detail: err.message });
      }
    });
  };
  const revoke = (key: any) => run(async () => {
    if (!window.confirm(`Turn off "${key.name}"? Machines using it will stop being accepted straight away.`)) return;
    try {
      await rpc('field', 'revoke_device_key', { p_id: key.id });
      toast.success('Key turned off');
      await reload();
    } catch (err: any) {
      toast.error('The key wasn’t turned off', { detail: err.message });
    }
  });

  return (
    <section className="card" aria-labelledby="keys">
      <div className="page-head"><h2 id="keys">Device keys</h2></div>
      <p className="muted">
        A machine or its gateway sends each reading with a key, the unit&apos;s serial number (or its id), the reading name, the value and the time.
        Readings named <code>meter</code> or the unit&apos;s meter unit (for example <code>hours</code>) also update its service plan.
      </p>
      {manager && (
        <form onSubmit={create} className={s.toolbar}>
          <label className={s.inlineCheck}><span className="muted">Name</span><input required maxLength={80} value={name} onChange={(e) => setName(e.target.value)} placeholder="For example: Site A gateway" /></label>
          <button className="primary" disabled={busy || !name.trim()}>Make a key</button>
        </form>
      )}
      {keys.length === 0 ? <p className="muted">No keys yet.</p> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Name</th><th>Ends in</th><th>Made</th><th>Last used</th><th>State</th>{manager && <th />}</tr></thead>
            <tbody>
              {keys.map((key) => (
                <tr key={key.id}>
                  <td><strong>{key.name}</strong></td>
                  <td><code>…{key.hint}</code></td>
                  <td>{formatDate(key.created_at)}</td>
                  <td>{when(key.last_used_at)}</td>
                  <td>{key.revoked_at ? <span className="badge">Off since {formatDate(key.revoked_at)}</span> : <span className="badge active">Working</span>}</td>
                  {manager && <td>{!key.revoked_at && <button className="small" disabled={busy} onClick={() => revoke(key)}>Turn off</button>}</td>}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {shown && (
        <Modal title={`Key for ${shown.name}`} onClose={() => setShown(null)}>
          <p><strong>Copy this key now.</strong> It is shown only once. If it is lost, turn it off and make a new one.</p>
          <p><code style={{ wordBreak: 'break-all', userSelect: 'all' }}>{shown.key}</code></p>
          <p className="muted">Machines call <code>field.device_reading</code> with: key, unit serial number, reading name, value and time.</p>
          <div className="form-actions">
            <button className="primary" onClick={() => { navigator.clipboard?.writeText(shown.key).then(() => toast.success('Key copied')).catch(() => undefined); }}>Copy key</button>
            <button type="button" onClick={() => setShown(null)}>Done</button>
          </div>
        </Modal>
      )}
    </section>
  );
}
