import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import SecurityNav from '@/components/SecurityNav';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { PageHead } from '@/components/AccountingKit';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Encryption: how data is protected at rest, the company's key register and the key rotation log (migration 8431)
export default function Encryption() {
  return <AppShell><EncryptionApp /></AppShell>;
}

type AtRest = { area: string; state: string; how: string };
type Key = {
  id: string; name: string; protects: string; algorithm: string; custody: string; rotation_days: number; version: number;
  status: 'active' | 'retired'; last_rotated_at: string; next_due: string; days_left: number; state: 'ok' | 'soon' | 'overdue' | 'retired'; why: string;
};
type LogRow = { source: 'key' | 'secret'; name: string; from_version?: number; to_version?: number; reason: string; note?: string; by: string | null; at: string };
type Overview = { at_rest: AtRest[]; keys: Key[]; log: LogRow[] };

const ALGORITHMS = ['AES-256-GCM', 'AES-256-CBC', 'RSA-2048', 'RSA-4096', 'ECDSA-P256', 'ChaCha20-Poly1305'];
const CUSTODY: Record<string, string> = { vault: 'Secrets vault', provider_kms: 'Cloud key service', hsm: 'Hardware security module', other: 'Somewhere else' };
const REASONS: Record<string, string> = { scheduled: 'On schedule', compromise_suspected: 'Might be leaked', employee_departure: 'Someone left', manual: 'Other' };
const STATE_BADGE: Record<Key['state'], string> = { ok: '', soon: 'due', overdue: 'overdue', retired: '' };
const STATE_LABEL: Record<Key['state'], string> = { ok: 'On track', soon: 'Due soon', overdue: 'Overdue', retired: 'Retired' };
const BLANK = { name: '', protects: '', algorithm: 'AES-256-GCM', custody: 'vault', rotation_days: 365 };

function EncryptionApp() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState(BLANK);
  const [rotating, setRotating] = useState<Key | null>(null);
  const [reason, setReason] = useState('scheduled');
  const [note, setNote] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(() => {
    setError('');
    return rpc<Overview>('public', 'enc_overview').then(setData).catch((e) => setError(e.message || 'Encryption settings did not load.'));
  }, []);
  useEffect(() => { load(); }, [load]);

  const addKey = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('public', 'enc_key_save', {
          p_id: null, p_name: form.name, p_protects: form.protects, p_algorithm: form.algorithm,
          p_custody: form.custody, p_rotation_days: Number(form.rotation_days), p_status: 'active'
        });
        toast.success('Key added to the register');
        setForm(BLANK);
        await load();
      } catch (err: any) { toast.error('Could not add the key', { detail: err.message }); }
    });
  };

  const retire = async (k: Key) => {
    const ok = await confirmDialog(`Retire ${k.name}?`, { detail: 'It stays in the register for old data but no longer falls due for rotation.', confirmLabel: 'Retire key' });
    if (!ok) return;
    run(async () => {
      try {
        await rpc('public', 'enc_key_save', {
          p_id: k.id, p_name: k.name, p_protects: k.protects, p_algorithm: k.algorithm,
          p_custody: k.custody, p_rotation_days: k.rotation_days, p_status: 'retired'
        });
        toast.success('Key retired');
        await load();
      } catch (err: any) { toast.error('Could not retire the key', { detail: err.message }); }
    });
  };

  const rotate = (e: FormEvent) => {
    e.preventDefault();
    if (!rotating) return;
    run(async () => {
      try {
        const v = await rpc<number>('public', 'enc_key_rotate', { p_id: rotating.id, p_reason: reason, p_note: note || null });
        toast.success(`Rotation recorded. ${rotating.name} is now version ${v}.`);
        setRotating(null); setNote(''); setReason('scheduled');
        await load();
      } catch (err: any) { toast.error('Could not record the rotation', { detail: err.message }); }
    });
  };

  const head = (
    <>
      <PageHead title="Encryption" line="How your data is protected when stored, the keys your company looks after, and every time a key was changed." />
      <SecurityNav />
    </>
  );

  if (error && !data) return <div className="stack">{head}<ErrorNotice title="Encryption settings didn't load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" role="status" aria-label="Loading encryption">{head}<SkeletonStats count={3} /><Skeleton height={200} /></div>;

  const active = data.keys.filter((k) => k.status === 'active');
  const overdue = data.keys.filter((k) => k.state === 'overdue');
  const soon = data.keys.filter((k) => k.state === 'soon');

  return (
    <div className="stack">
      {head}
      <div className="stats">
        <div className="card"><div className="stat-label">Keys in use</div><div className="stat-value">{active.length}</div></div>
        <div className="card"><div className="stat-label">Rotation overdue</div><div className="stat-value">{overdue.length}</div></div>
        <div className="card"><div className="stat-label">Due within 14 days</div><div className="stat-value">{soon.length}</div></div>
      </div>

      <section className="card stack">
        <h2>Data at rest</h2>
        <p className="muted">These protections are always on. Nobody, including admins, can switch them off.</p>
        <div className="table-wrap">
          <table>
            <thead><tr><th>What</th><th>Status</th><th>How</th></tr></thead>
            <tbody>
              {data.at_rest.map((r) => (
                <tr key={r.area}><td>{r.area}</td><td><span className="badge approved">{r.state}</span></td><td className="muted">{r.how}</td></tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>

      <section className="card stack">
        <h2>Your encryption keys</h2>
        <p className="muted">A register of keys your company manages. Only the details are kept here, never the key itself.</p>
        {data.keys.length === 0 ? (
          <EmptyState compact icon="settings" title="No keys registered yet" line="Add a key below to track when it is due to be changed." />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Key</th><th>Protects</th><th>Type</th><th>Kept in</th><th>Version</th><th>Last changed</th><th>Status</th><th>Why?</th><th /></tr></thead>
              <tbody>
                {data.keys.map((k) => (
                  <tr key={k.id}>
                    <td><strong>{k.name}</strong></td>
                    <td className="muted">{k.protects || '-'}</td>
                    <td>{k.algorithm}</td>
                    <td>{CUSTODY[k.custody] || k.custody}</td>
                    <td>v{k.version}</td>
                    <td>{formatDate(k.last_rotated_at)}</td>
                    <td><span className={`badge ${STATE_BADGE[k.state]}`}>{STATE_LABEL[k.state]}</span></td>
                    <td className="muted">{k.why}</td>
                    <td style={{ whiteSpace: 'nowrap' }}>
                      {k.status === 'active' && <>
                        <button type="button" className="btn small" onClick={() => setRotating(k)} disabled={busy}>Record rotation</button>{' '}
                        <button type="button" className="btn ghost small" onClick={() => retire(k)} disabled={busy}>Retire</button>
                      </>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}

        {rotating && (
          <form className="card stack" onSubmit={rotate} aria-labelledby="rotate-key">
            <h3 id="rotate-key">Record a rotation for {rotating.name}</h3>
            <p className="muted">Change the key where it lives first, then record it here. The version goes up by one and the clock restarts.</p>
            <label>Reason
              <select value={reason} onChange={(e) => setReason(e.target.value)}>
                {Object.entries(REASONS).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
              </select>
            </label>
            <label>Note (optional)<input maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} /></label>
            <div style={{ display: 'flex', gap: 8 }}>
              <button type="submit" className="btn primary" disabled={busy}>Record rotation</button>
              <button type="button" className="btn ghost" onClick={() => setRotating(null)}>Cancel</button>
            </div>
          </form>
        )}

        <form className="stack" onSubmit={addKey}>
          <h3>Add a key</h3>
          <div style={{ display: 'flex', flexWrap: 'wrap', gap: 12, alignItems: 'end' }}>
            <label>Name<input required maxLength={80} placeholder="Payroll file key" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <label>What it protects<input maxLength={200} placeholder="Bank details in payroll exports" value={form.protects} onChange={(e) => setForm({ ...form, protects: e.target.value })} /></label>
            <label>Type
              <select value={form.algorithm} onChange={(e) => setForm({ ...form, algorithm: e.target.value })}>
                {ALGORITHMS.map((a) => <option key={a} value={a}>{a}</option>)}
              </select>
            </label>
            <label>Kept in
              <select value={form.custody} onChange={(e) => setForm({ ...form, custody: e.target.value })}>
                {Object.entries(CUSTODY).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
              </select>
            </label>
            <label>Change every (days)<input type="number" min={30} max={1095} required value={form.rotation_days} onChange={(e) => setForm({ ...form, rotation_days: Number(e.target.value) })} /></label>
            <button type="submit" className="btn primary" disabled={busy || !form.name.trim()}>Add key</button>
          </div>
        </form>
      </section>

      <section className="card stack">
        <h2>Key rotation log</h2>
        <p className="muted">Every key and secret change, newest first. This log cannot be edited or deleted.</p>
        {data.log.length === 0 ? (
          <EmptyState compact icon="inbox" title="No rotations yet" line="Rotations recorded here and in the secrets vault show up in this list." />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>When</th><th>What</th><th>Kind</th><th>Version</th><th>Reason</th><th>By</th><th>Note</th></tr></thead>
              <tbody>
                {data.log.map((r, i) => (
                  <tr key={`${r.source}-${r.at}-${i}`}>
                    <td>{formatDate(r.at)}</td>
                    <td>{r.name}</td>
                    <td>{r.source === 'key' ? 'Encryption key' : 'Secret'}</td>
                    <td>{r.to_version ? `v${r.from_version} to v${r.to_version}` : '-'}</td>
                    <td>{REASONS[r.reason] || r.reason}</td>
                    <td>{r.by || '-'}</td>
                    <td className="muted">{r.note || '-'}</td>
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
