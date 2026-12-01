import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/access.module.css';

// Secrets Vault: Encrypted API keys and rotation management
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
  const rotateSecret = (event: FormEvent, secretId: number) => {
    event.preventDefault();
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
        <div className="page-head"><div><h1>Secrets Vault</h1></div></div>
        <ErrorNotice title="Secrets didn't load" message={failed} onRetry={retry} />
      </div>
    );
  }

  if (!secrets) {
    return <div className="stack" role="status" aria-label="Loading secrets"><Skeleton width={200} height={28} /><SkeletonStats count={3} /><Skeleton width="100%" height={160} /></div>;
  }

  const needsRotation = secrets.filter(s => s.days_until_rotation <= 7 && s.days_until_rotation > 0);
  const overdue = secrets.filter(s => s.days_until_rotation <= 0);

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Secrets Vault</h1>
          <p className="muted">API keys and secrets stored encrypted in the vault. Rotation due every 90 days by default. Values are never shown or logged.</p>
        </div>
        <div style={{ display: 'flex', gap: '0.5rem' }}>
          <span className={`badge ${overdue.length > 0 ? 'danger' : 'muted'}`}>{overdue.length} overdue</span>
          <span className={`badge ${needsRotation.length > 0 ? 'warning' : 'muted'}`}>{needsRotation.length} due soon</span>
        </div>
      </div>

      {/* Rotation Status */}
      {overdue.length > 0 && (
        <div className="card danger" style={{ background: '#ffe6e6', padding: '1rem' }}>
          <strong>Rotation Overdue:</strong>
          <ul style={{ marginTop: '0.5rem' }}>
            {overdue.map(s => (
              <li key={s.id}>{s.service_name} ({s.environment}) - {Math.abs(s.days_until_rotation)} days overdue</li>
            ))}
          </ul>
        </div>
      )}

      {needsRotation.length > 0 && (
        <div className="card warning" style={{ background: '#fffce6', padding: '1rem' }}>
          <strong>Rotation Due Soon:</strong>
          <ul style={{ marginTop: '0.5rem' }}>
            {needsRotation.map(s => (
              <li key={s.id}>{s.service_name} ({s.environment}) - {s.days_until_rotation} days</li>
            ))}
          </ul>
        </div>
      )}

      {/* Active Secrets */}
      <div>
        <h2>Active Secrets</h2>
        <table>
          <thead>
            <tr>
              <th>Service</th>
              <th>Type</th>
              <th>Environment</th>
              <th>Key Prefix</th>
              <th>Last Rotated</th>
              <th>Next Rotation</th>
              <th>Days Until Rotation</th>
              <th>Action</th>
            </tr>
          </thead>
          <tbody>
            {secrets.filter(s => s.is_active).map((secret) => (
              <tr key={secret.id} style={{ background: secret.days_until_rotation <= 0 ? '#fff5f5' : secret.days_until_rotation <= 7 ? '#fffef0' : '' }}>
                <td><strong>{secret.service_name}</strong></td>
                <td>{secret.secret_type}</td>
                <td><span className={`badge ${secret.environment === 'production' ? 'danger' : 'info'}`}>{secret.environment}</span></td>
                <td><code style={{ fontSize: '0.85em' }}>{secret.key_prefix}</code></td>
                <td><small>{new Date(secret.last_rotated_at).toLocaleDateString()}</small></td>
                <td><small>{new Date(secret.next_rotation_at).toLocaleDateString()}</small></td>
                <td>
                  <strong className={
                    secret.days_until_rotation <= 0 ? 'danger' :
                    secret.days_until_rotation <= 7 ? 'warning' :
                    ''
                  }>
                    {secret.days_until_rotation} days
                  </strong>
                </td>
                <td>
                  <button
                    type="button"
                    onClick={() => { setRotationDialog(secret.id); setRotationValue(''); }}
                    style={{ fontSize: '0.9em', padding: '0.25rem 0.5rem' }}
                  >
                    Rotate
                  </button>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      {/* Add Secret */}
      <div>
        <h2>Store a Secret</h2>
        <form onSubmit={addSecret} className={a.form}>
          <div className={a.field}>
            <label>Service</label>
            <input type="text" placeholder="e.g., stripe" value={service} onChange={(e) => setService(e.target.value)} required />
          </div>
          <div className={a.field}>
            <label>Type</label>
            <select value={secretType} onChange={(e) => setSecretType(e.target.value)}>
              <option value="api_key">API key</option>
              <option value="webhook_secret">Webhook secret</option>
              <option value="oauth_token">OAuth token</option>
              <option value="private_key">Private key</option>
            </select>
          </div>
          <div className={a.field}>
            <label>Environment</label>
            <select value={environment} onChange={(e) => setEnvironment(e.target.value)}>
              <option value="test">Test</option>
              <option value="staging">Staging</option>
              <option value="production">Production</option>
            </select>
          </div>
          <div className={a.field}>
            <label>Secret Value</label>
            <input type="password" autoComplete="off" value={secretValue} onChange={(e) => setSecretValue(e.target.value)} required minLength={8} />
          </div>
          <button type="submit" disabled={busy}>{busy ? 'Storing...' : 'Store Secret'}</button>
        </form>
      </div>

      {/* Rotation Dialog */}
      {rotationDialog !== null && (
        <div className="card" style={{ padding: '1rem', background: '#f9f9f9', marginTop: '1rem' }}>
          <h3>Rotate Secret</h3>
          <form onSubmit={(e) => rotateSecret(e, rotationDialog)} className={a.form}>
            <div className={a.field}>
              <label>Rotation Reason</label>
              <select value={rotationReason} onChange={(e) => setRotationReason(e.target.value)}>
                <option value="">Select reason...</option>
                <option value="scheduled">Scheduled rotation</option>
                <option value="compromise_suspected">Compromise suspected</option>
                <option value="employee_departure">Employee departure</option>
                <option value="manual">Manual rotation</option>
              </select>
            </div>
            <div className={a.field}>
              <label>New Secret Value</label>
              <input type="password" autoComplete="off" value={rotationValue} onChange={(e) => setRotationValue(e.target.value)} required minLength={8} />
            </div>
            <div style={{ display: 'flex', gap: '0.5rem' }}>
              <button type="submit" disabled={busy || !rotationReason || rotationValue.length < 8}>
                {busy ? 'Processing...' : 'Confirm Rotation'}
              </button>
              <button type="button" onClick={() => setRotationDialog(null)}>
                Cancel
              </button>
            </div>
            <p className="muted" style={{ marginTop: '0.5rem', fontSize: '0.9em' }}>
              Create the new key at the provider first, paste it here, then revoke the old key at the provider.
            </p>
          </form>
        </div>
      )}

      {/* Security Best Practices */}
      <div>
        <h2>Secrets Management Best Practices</h2>
        <div className="card" style={{ padding: '1rem', background: '#f0f8ff' }}>
          <ul>
            <li><strong>Never log secrets:</strong> Keys are encrypted at rest in the vault; only a fingerprint is kept here</li>
            <li><strong>Rotate every 90 days:</strong> This page shows what is overdue or due within 7 days</li>
            <li><strong>Revoke old keys:</strong> After rotating here, revoke the old key at the provider</li>
            <li><strong>Unique keys per service:</strong> Each integration gets its own API key</li>
            <li><strong>Audit all changes:</strong> Every stored or rotated secret is logged with user, time and IP</li>
            <li><strong>Environment separation:</strong> Test keys separate from production</li>
            <li><strong>Compromise response:</strong> Rotate immediately with reason "Compromise suspected"</li>
          </ul>
        </div>
      </div>

      {/* Access Log */}
      <div>
        <h2>Recent Secret Access</h2>
        <p className="muted">Only owners and admins can see this page. Every change is logged.</p>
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
            {accessLog.length === 0 ? (
              <tr>
                <td colSpan={4} style={{ textAlign: 'center', padding: '2rem' }} className="muted">No secret activity yet.</td>
              </tr>
            ) : accessLog.map((row) => (
              <tr key={row.id}>
                <td>{row.service_name} ({row.environment})</td>
                <td>{row.action}{row.reason ? ` (${row.reason.replace(/_/g, ' ')})` : ''}</td>
                <td><code style={{ fontSize: '0.85em' }}>{row.user_id ? `${row.user_id.substring(0, 8)}...` : '-'}</code></td>
                <td><small>{new Date(row.created_at).toLocaleString()}</small></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </div>
  );
}
