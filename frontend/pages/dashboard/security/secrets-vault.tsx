import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { FilterPills } from '@/components/AccountingKit';
import { confirmDialog } from '@/components/ConfirmDialog';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/access.module.css';

// Secrets vault: encrypted API keys and when each one is due to be rotated
export default function SecretsVault() {
  return <AppShell><VaultApp /></AppShell>;
}

type Secret = {
  id: number;
  service_name: string;
  secret_type: string;
  key_prefix: string;
  environment: string;
  rotation_schedule_days: number;
  last_rotated_at: string;
  next_rotation_at: string;
  is_active: boolean;
  days_until_rotation: number;
};

type AccessRow = {
  id: number;
  service_name: string;
  environment: string;
  action: string;
  reason?: string;
  user_id?: string;
  success: boolean;
  created_at: string;
};

type DueFilter = 'all' | 'overdue' | 'soon';

const DUE_SOON_DAYS = 7;
const words = (value: string) => value.replace(/_/g, ' ');
const days = (n: number) => `${Math.abs(n).toLocaleString()} ${Math.abs(n) === 1 ? 'day' : 'days'}`;
const isOverdue = (s: Secret) => s.days_until_rotation <= 0;
const isSoon = (s: Secret) => s.days_until_rotation > 0 && s.days_until_rotation <= DUE_SOON_DAYS;

const PRACTICES = [
  ['Never log secrets', 'keys are encrypted at rest in the vault; only a fingerprint is kept here'],
  ['Rotate every 90 days', 'this page shows what is overdue or due within 7 days'],
  ['Revoke old keys', 'after rotating here, revoke the old key at the provider'],
  ['One key per service', 'each integration gets its own API key'],
  ['Every change is recorded', 'each stored or rotated secret is logged with user, time and IP'],
  ['Keep environments apart', 'test keys stay separate from production'],
  ['If a key leaks', 'rotate straight away with the reason “Compromise suspected”']
];

function VaultApp() {
  const [secrets, setSecrets] = useState<Secret[] | null>(null);
  const [failed, setFailed] = useState('');
  const [rotationDialog, setRotationDialog] = useState<number | null>(null);
  const [rotationReason, setRotationReason] = useState('');
  const [rotationValue, setRotationValue] = useState('');
  const [accessLog, setAccessLog] = useState<AccessRow[]>([]);
  const [service, setService] = useState('');
  const [secretType, setSecretType] = useState('api_key');
  const [environment, setEnvironment] = useState('test');
  const [secretValue, setSecretValue] = useState('');
  const [due, setDue] = useState<DueFilter>('all');
  const [search, setSearch] = useState('');
  const { busy, run: once } = useSubmit();

  const load = async () => {
    const data = await rpc<{ secrets: Secret[]; access_log: AccessRow[] }>('grc', 'zt_secrets');
    setSecrets(data.secrets || []);
    setAccessLog(data.access_log || []);
  };

  const retry = () => {
    setFailed('');
    load().catch((err) => setFailed(err.message || 'Secrets didn\'t load.'));
  };

  useEffect(retry, []);

  const addSecret = (event: FormEvent) => {
    event.preventDefault();
    once(async () => {
      try {
        await rpc('grc', 'zt_add_secret', {
          p_service_name: service,
          p_secret_type: secretType,
          p_environment: environment,
          p_value: secretValue
        });
        toast.success('Secret stored in the vault');
        setService('');
        setSecretValue('');
        await load();
      } catch (err: any) {
        toast.error(err.message || 'Secret was not stored');
      }
    });
  };

  // Replaces the stored value and restarts the rotation clock. The old key must still be revoked at the provider.
  const rotateSecret = async (event: FormEvent, secretId: number) => {
    event.preventDefault();
    const target = secrets?.find((s) => s.id === secretId);
    const ok = await confirmDialog(`Replace the stored ${target ? `${target.service_name} (${target.environment})` : ''} secret?`, {
      detail: 'The old value is overwritten and can’t be recovered here. Anything still using it will stop working once you revoke it at the provider.',
      confirmLabel: 'Rotate secret',
      danger: true
    });
    if (!ok) return;
    once(async () => {
      try {
        await rpc('grc', 'zt_rotate_secret', {
          p_secret_id: secretId,
          p_new_value: rotationValue,
          p_reason: rotationReason
        });
        toast.success('Secret rotated. Revoke the old key at the provider.');
        setRotationDialog(null);
        setRotationReason('');
        setRotationValue('');
        await load();
      } catch (err: any) {
        toast.error(err.message || 'Rotation failed');
      }
    });
  };

  if (failed && !secrets) {
    return (
      <div className="stack">
        <div className="page-head"><div><h1>Secrets vault</h1></div></div>
        <ErrorNotice title="Secrets didn't load" message={failed} onRetry={retry} />
      </div>
    );
  }

  if (!secrets) {
    return <div className="stack" role="status" aria-label="Loading secrets"><Skeleton width={200} height={28} /><SkeletonStats count={3} /><Skeleton width="100%" height={160} /></div>;
  }

  const active = secrets.filter((s) => s.is_active);
  const needsRotation = secrets.filter(isSoon);
  const overdue = secrets.filter(isOverdue);
  const term = search.trim().toLowerCase();
  const shown = active
    .filter((s) => due === 'all' || (due === 'overdue' ? isOverdue(s) : isSoon(s)))
    .filter((s) => !term || `${s.service_name} ${s.secret_type} ${s.environment} ${s.key_prefix}`.toLowerCase().includes(term));
  const rotating = rotationDialog !== null ? secrets.find((s) => s.id === rotationDialog) : undefined;

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Secrets vault</h1>
          <p className="muted">API keys and secrets, stored encrypted. Rotation is due every 90 days by default. Values are never shown or logged.</p>
        </div>
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">Active secrets</div><div className="stat-value">{active.length.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Rotation overdue</div><div className={`stat-value ${overdue.length ? a.no : ''}`}>{overdue.length.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Due within {DUE_SOON_DAYS} days</div><div className="stat-value">{needsRotation.length.toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Production keys</div><div className="stat-value">{active.filter((s) => s.environment === 'production').length.toLocaleString()}</div></div>
      </div>

      {(overdue.length > 0 || needsRotation.length > 0) && (
        <section className="card stack" role="status">
          <h2>Needs rotating</h2>
          <ul>
            {overdue.map((s) => (
              <li key={s.id}><strong>{s.service_name}</strong> ({s.environment}) <span className="badge overdue">{days(s.days_until_rotation)} overdue</span></li>
            ))}
            {needsRotation.map((s) => (
              <li key={s.id}><strong>{s.service_name}</strong> ({s.environment}) <span className="badge due">Due in {days(s.days_until_rotation)}</span></li>
            ))}
          </ul>
        </section>
      )}

      <section className="card stack">
        <h2>Active secrets</h2>
        {active.length === 0 ? (
          <EmptyState compact icon="settings" title="No secrets stored yet" line="Store your first API key below. Only a short prefix is ever shown." />
        ) : (
          <>
            <div className={a.row}>
              <label>
                Search
                <input type="search" aria-label="Search secrets" placeholder="Service, type, environment or prefix" value={search} onChange={(e) => setSearch(e.target.value)} />
              </label>
            </div>
            <FilterPills<DueFilter>
              label="Filter by rotation"
              value={due}
              onChange={setDue}
              options={[
                { id: 'all', label: 'All', count: active.length },
                { id: 'overdue', label: 'Overdue', count: active.filter(isOverdue).length },
                { id: 'soon', label: 'Due soon', count: active.filter(isSoon).length }
              ]}
            />
            {shown.length === 0
              ? <EmptyState compact icon="search" title="No matching secrets" line="Try another filter or search." />
              : <SecretTable rows={shown} onRotate={(id) => { setRotationDialog(id); setRotationValue(''); }} />}
          </>
        )}
      </section>

      {rotationDialog !== null && (
        <section className="card stack" aria-labelledby="rotate-title">
          <h2 id="rotate-title">Rotate {rotating ? `${rotating.service_name} (${rotating.environment})` : 'secret'}</h2>
          <form onSubmit={(e) => rotateSecret(e, rotationDialog)} className="stack">
            <div className="form-grid">
              <label>
                Reason
                <select value={rotationReason} onChange={(e) => setRotationReason(e.target.value)} required>
                  <option value="">Choose a reason…</option>
                  <option value="scheduled">Scheduled rotation</option>
                  <option value="compromise_suspected">Compromise suspected</option>
                  <option value="employee_departure">Employee departure</option>
                  <option value="manual">Manual rotation</option>
                </select>
              </label>
              <label>
                New secret value
                <input type="password" autoComplete="off" value={rotationValue} onChange={(e) => setRotationValue(e.target.value)} required minLength={8} />
              </label>
            </div>
            <p className="muted small">Create the new key at the provider first, paste it here, then revoke the old key at the provider.</p>
            <div className="row-actions">
              <button type="button" className="ghost" onClick={() => setRotationDialog(null)}>Cancel</button>
              <button type="submit" className="primary" disabled={busy || !rotationReason || rotationValue.length < 8}>
                {busy ? 'Rotating…' : 'Rotate secret'}
              </button>
            </div>
          </form>
        </section>
      )}

      <section className="card stack">
        <h2>Store a secret</h2>
        <form onSubmit={addSecret} className="stack">
          <div className="form-grid">
            <label>
              Service
              <input type="text" placeholder="e.g. stripe" value={service} onChange={(e) => setService(e.target.value)} required />
            </label>
            <label>
              Type
              <select value={secretType} onChange={(e) => setSecretType(e.target.value)}>
                <option value="api_key">API key</option>
                <option value="webhook_secret">Webhook secret</option>
                <option value="oauth_token">OAuth token</option>
                <option value="private_key">Private key</option>
              </select>
            </label>
            <label>
              Environment
              <select value={environment} onChange={(e) => setEnvironment(e.target.value)}>
                <option value="test">Test</option>
                <option value="staging">Staging</option>
                <option value="production">Production</option>
              </select>
            </label>
            <label>
              Secret value
              <input type="password" autoComplete="off" value={secretValue} onChange={(e) => setSecretValue(e.target.value)} required minLength={8} />
            </label>
          </div>
          <div><button type="submit" className="primary" disabled={busy}>{busy ? 'Storing…' : 'Store secret'}</button></div>
        </form>
      </section>

      <section className="card stack">
        <h2>Recent secret activity</h2>
        <p className="muted small">Only owners and admins can see this page. Every change is logged.</p>
        {accessLog.length === 0
          ? <EmptyState compact icon="clock" title="No secret activity yet" line="Each time a secret is stored or rotated, it is recorded here." />
          : <AccessTable rows={accessLog} />}
      </section>

      <section className="card">
        <h2>Good practice</h2>
        <ul>{PRACTICES.map(([name, line]) => <li key={name}><strong>{name}:</strong> {line}</li>)}</ul>
      </section>
    </div>
  );
}

function SecretTable({ rows, onRotate }: { rows: Secret[]; onRotate: (id: number) => void }) {
  return (
    <div className="table-wrap">
      <table>
        <thead>
          <tr>
            <th>Service</th>
            <th>Type</th>
            <th>Environment</th>
            <th>Key prefix</th>
            <th>Last rotated</th>
            <th>Next rotation</th>
            <th>Status</th>
            <th><span className="sr-only">Actions</span></th>
          </tr>
        </thead>
        <tbody>
          {rows.map((secret) => (
            <tr key={secret.id}>
              <td><strong>{secret.service_name}</strong></td>
              <td>{words(secret.secret_type)}</td>
              <td><span className={`badge ${secret.environment === 'production' ? 'urgent' : 'info'}`}>{secret.environment}</span></td>
              <td><code className="small">{secret.key_prefix}</code></td>
              <td className="small">{formatDate(secret.last_rotated_at)}</td>
              <td className="small">{formatDate(secret.next_rotation_at)}</td>
              <td>
                {isOverdue(secret)
                  ? <span className="badge overdue">{days(secret.days_until_rotation)} overdue</span>
                  : <span className={`badge ${isSoon(secret) ? 'due' : 'active'}`}>{days(secret.days_until_rotation)} left</span>}
              </td>
              <td>
                <div className="row-actions">
                  <button type="button" onClick={() => onRotate(secret.id)} aria-label={`Rotate ${secret.service_name} ${secret.environment} secret`}>Rotate</button>
                </div>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function AccessTable({ rows }: { rows: AccessRow[] }) {
  return (
    <div className="table-wrap">
      <table>
        <thead>
          <tr>
            <th>Service</th>
            <th>Action</th>
            <th>User</th>
            <th>Time</th>
          </tr>
        </thead>
        <tbody>
          {rows.map((row) => (
            <tr key={row.id}>
              <td>{row.service_name} <span className="muted">({row.environment})</span></td>
              <td>{row.action}{row.reason ? ` (${words(row.reason)})` : ''}</td>
              <td><code className="small" title={row.user_id}>{row.user_id ? `${row.user_id.substring(0, 8)}…` : '-'}</code></td>
              <td className="small">{new Date(row.created_at).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
