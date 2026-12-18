import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { accessApi, DeviceRule } from '@/lib/access';

const MODES: { value: DeviceRule['mode']; label: string }[] = [
  { value: 'off', label: 'Off' },
  { value: 'audit', label: 'Audit only: remember devices, ask no one' },
  { value: 'enforce', label: 'On: ask for a second code on a new device' },
];

// Owner-only card for the "second code on a new device" rule (migration 8621).
export default function DeviceRuleCard() {
  const [rule, setRule] = useState<DeviceRule | null>(null);
  const [mode, setMode] = useState<DeviceRule['mode']>('off');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  const load = async () => {
    try {
      const r = await accessApi.deviceRule();
      setRule(r);
      setMode(r.mode);
    } catch (e: any) {
      setError(e?.message || 'Could not load the new-device rule');
    }
  };
  useEffect(() => { load(); }, []);

  const save = async () => {
    setBusy(true);
    setError('');
    try {
      await accessApi.saveDeviceRule(mode);
      toast.success('New-device rule saved');
      await load();
    } catch (e: any) {
      setError(e?.message || 'Could not save');
    } finally {
      setBusy(false);
    }
  };

  if (!rule && !error) return null;
  const devices = rule?.devices || [];

  return (
    <div className="card" style={{ marginTop: 16 }}>
      <h2>New devices</h2>
      <p className="muted">
        When this is on, anyone signing in from a phone or computer they have not used before must enter a second code
        first. After that the device is remembered. People need two-step sign-in set up on the Security page.
        Owners are never blocked. Try audit mode first to see which devices your team uses.
      </p>
      <div className="form-grid">
        <label>Rule
          <select value={mode} onChange={(e) => setMode(e.target.value as DeviceRule['mode'])}>
            {MODES.map((m) => <option key={m.value} value={m.value}>{m.label}</option>)}
          </select>
        </label>
      </div>
      {error && <p className="error" role="alert">{error}</p>}
      <div className="form-actions">
        <button className="primary" disabled={busy || mode === rule?.mode} onClick={save}>Save</button>
      </div>

      <h3 style={{ marginTop: 16 }}>Devices used in the last 7 days</h3>
      {devices.length === 0 ? (
        <p className="muted">None recorded yet. Devices are recorded once the rule is in audit or on.</p>
      ) : (
        <table className="table">
          <thead><tr><th>Person</th><th>Browser</th><th>First seen</th><th>Last seen</th><th>Code entered</th></tr></thead>
          <tbody>
            {devices.map((d, i) => (
              <tr key={i}>
                <td>{d.email || '—'}</td>
                <td title={d.browser || ''}>{(d.browser || 'Unknown').slice(0, 40)}</td>
                <td>{formatDate(d.first_seen)}</td>
                <td>{formatDate(d.last_seen)}</td>
                <td>{d.verified ? 'Yes' : 'Not yet'}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </div>
  );
}
