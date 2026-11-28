import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { getSupabase } from '@/lib/supabase';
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

function VaultApp() {
  const [secrets, setSecrets] = useState<Secret[] | null>(null);
  const [failed, setFailed] = useState('');
  const [rotationDialog, setRotationDialog] = useState<number | null>(null);
  const [rotationReason, setRotationReason] = useState('');
  const { busy, run: once } = useSubmit();

  const load = async () => {
    const { data, error } = await getSupabase().rpc('list_secrets_metadata', {
      p_tenant_id: (await getSupabase().auth.getUser()).data.user?.user_metadata?.tenant_id
    });
    if (error) throw error;
    setSecrets(data || []);
  };

  const retry = () => {
    setFailed('');
    load().catch((err) => setFailed(err.message || 'Secrets didn\'t load.'));
  };

  useEffect(retry, []);

  const rotateSecret = (event: FormEvent, secretId: number) => {
    event.preventDefault();
    once(async () => {
      try {
        // Log the rotation action (actual rotation handled server-side)
        const { error } = await getSupabase()
          .from('security.secret_rotation_history')
          .insert({
            secret_id: secretId,
            old_secret_hash: 'placeholder',  // Actual hash in production
            new_secret_hash: 'placeholder',
            rotation_reason: rotationReason || 'manual',
            old_key_valid_until: new Date(Date.now() + 24 * 60 * 60 * 1000)  // 24h grace period
          });
        if (error) throw error;

        toast.success('Secret rotation scheduled. Old key valid for 24 hours.');
        setRotationDialog(null);
        setRotationReason('');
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
          <p className="muted">Encrypted API keys and secrets management. Keys rotated every 90 days. Never logged in plain text.</p>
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
                    onClick={() => setRotationDialog(secret.id)}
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
            <div style={{ display: 'flex', gap: '0.5rem' }}>
              <button type="submit" disabled={busy || !rotationReason}>
                {busy ? 'Processing...' : 'Confirm Rotation'}
              </button>
              <button type="button" onClick={() => setRotationDialog(null)}>
                Cancel
              </button>
            </div>
            <p className="muted" style={{ marginTop: '0.5rem', fontSize: '0.9em' }}>
              Old key will remain valid for 24 hours during transition.
            </p>
          </form>
        </div>
      )}

      {/* Security Best Practices */}
      <div>
        <h2>Secrets Management Best Practices</h2>
        <div className="card" style={{ padding: '1rem', background: '#f0f8ff' }}>
          <ul>
            <li><strong>Never log secrets:</strong> Keys are encrypted at rest; plaintext never appears in logs</li>
            <li><strong>Rotate every 90 days:</strong> Automatic reminders and enforcement</li>
            <li><strong>Grace period:</strong> Old key remains valid 24 hours after rotation</li>
            <li><strong>Unique keys per service:</strong> Each integration gets its own API key</li>
            <li><strong>Audit all access:</strong> Every view of a secret is logged with user, time, IP</li>
            <li><strong>Environment separation:</strong> Test keys separate from production</li>
            <li><strong>Compromise response:</strong> Immediate rotation available; old key revoked on-demand</li>
          </ul>
        </div>
      </div>

      {/* Access Log */}
      <div>
        <h2>Recent Secret Access</h2>
        <p className="muted">Only admins can view secrets. All access is logged.</p>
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
            <tr>
              <td colSpan={4} style={{ textAlign: 'center', padding: '2rem' }} className="muted">
                Access log loads from security.secret_access_log table
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
  );
}
