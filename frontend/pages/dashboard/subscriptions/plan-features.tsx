import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats } from '@/components/Skeleton';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

// What each plan includes, and which plans customers may switch to themselves (migration 6972).
// Your own app reads a customer's features from /api/billing/entitlements/<their subscription link token>.
export default function PlanFeatures() {
  return <AppShell><FeaturesApp /></AppShell>;
}

type Feature = { key: string; label: string; limit: string; per_unit: boolean };
const toKey = (label: string) => label.toLowerCase().replace(/[^a-z0-9]+/g, '_').replace(/^_+|_+$/g, '').replace(/^(\d)/, 'f_$1').slice(0, 40);

function FeaturesApp() {
  const canEdit = !!useAccount()?.isManager;
  const [plans, setPlans] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<string>('');
  const [rows, setRows] = useState<Feature[]>([]);
  const [busy, setBusy] = useState(false);

  const load = async () => {
    try { setPlans(await rpc<any[]>('billing', 'plan_features_list')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const open = (p: any) => {
    setEditing(p.id);
    setRows((p.features || []).map((f: any) => ({ key: f.key, label: f.label, limit: f.limit == null ? '' : String(f.limit), per_unit: !!f.per_unit })));
  };
  const save = async () => {
    setBusy(true);
    try {
      setPlans(await rpc<any[]>('billing', 'plan_features_save', {
        p_plan: editing,
        p_features: rows.filter((r) => r.label.trim()).map((r) => ({ key: r.key || toKey(r.label), label: r.label.trim(), limit: r.limit === '' ? null : r.limit, per_unit: r.per_unit }))
      }));
      setEditing(''); toast.success('Features saved');
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); } finally { setBusy(false); }
  };
  const toggleSwitch = async (p: any) => {
    try { await rpc('billing', 'plan_switch_set', { p_plan: p.id, p_on: !p.portal_switch }); await load(); } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  };

  return (
    <div className="stack">
      <SubscriptionsNav />
      <div className="page-head">
        <div>
          <h1>Plan features</h1>
          <p className="muted">What each plan includes, and which plans customers can switch between on their own subscription page.</p>
        </div>
      </div>
      <ErrorNotice title="Could not load plans" message={error} onRetry={load} />
      {!plans ? (error ? null : <SkeletonStats count={2} />) : plans.length === 0 ? (
        <div className="card"><EmptyState icon="list" title="No plans yet" line="Add a plan under Plans first." /></div>
      ) : (
        <>
          {plans.map((p) => (
            <section key={p.id} className="card stack" aria-label={p.name}>
              <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
                <h2 style={{ margin: 0, fontSize: 'var(--text-md)' }}>{p.name}</h2>
                <label className="check small"><input type="checkbox" checked={!!p.portal_switch} disabled={!canEdit} onChange={() => toggleSwitch(p)} /> Customers can switch to and from this plan themselves</label>
              </div>
              {editing === p.id ? (
                <div className="stack">
                  {rows.map((r, i) => (
                    <div key={i} style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
                      <label style={{ flex: 2, minWidth: 160 }}>Feature<input maxLength={80} value={r.label} placeholder="Team members"
                        onChange={(e) => setRows(rows.map((x, j) => (j === i ? { ...x, label: e.target.value, key: x.key || '' } : x)))} /></label>
                      <label style={{ flex: 1, minWidth: 120 }}>Code<input maxLength={40} value={r.key || toKey(r.label)} onChange={(e) => setRows(rows.map((x, j) => (j === i ? { ...x, key: e.target.value } : x)))} /></label>
                      <label style={{ width: 110 }}>Up to<input type="number" min={0} value={r.limit} placeholder="No limit" onChange={(e) => setRows(rows.map((x, j) => (j === i ? { ...x, limit: e.target.value } : x)))} /></label>
                      <label className="check small"><input type="checkbox" checked={r.per_unit} onChange={(e) => setRows(rows.map((x, j) => (j === i ? { ...x, per_unit: e.target.checked } : x)))} /> per quantity</label>
                      <button type="button" className="small" onClick={() => setRows(rows.filter((_, j) => j !== i))}>Remove</button>
                    </div>
                  ))}
                  <div className="form-actions">
                    <button type="button" className="small" onClick={() => setRows([...rows, { key: '', label: '', limit: '', per_unit: false }])}>Add a feature</button>
                    <button type="button" className="primary small" disabled={busy} onClick={save}>Save</button>
                    <button type="button" className="small" onClick={() => setEditing('')}>Cancel</button>
                  </div>
                </div>
              ) : (
                <>
                  {p.features.length === 0 ? <p className="muted small" style={{ margin: 0 }}>No features listed.</p> : (
                    <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
                      {p.features.map((f: any) => <li key={f.key}>{f.label}{f.limit != null ? `: up to ${Number(f.limit).toLocaleString()}${f.per_unit ? ' each' : ''}` : ''} <span className="muted">({f.key})</span></li>)}
                    </ul>
                  )}
                  {canEdit && <div><button type="button" className="small" onClick={() => open(p)}>Edit features</button></div>}
                </>
              )}
            </section>
          ))}
          <p className="muted small">Your own app can read what a customer has: <code>GET /api/billing/entitlements/&lt;their subscription link token&gt;</code>. Keep the token private.</p>
        </>
      )}
    </div>
  );
}
