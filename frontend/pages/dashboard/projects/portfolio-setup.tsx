import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function PortfolioSetup() {
  return <AppShell><SetupApp /></AppShell>;
}

type Settings = { monthly_capacity_hours: number; w_value: number; w_fit: number; w_urgency: number; w_risk: number; w_effort: number };
type Bucket = { id: string; name: string; target_pct: number };
type Gate = { id: string; position: number; name: string; checklist: string | null; items: number };
type Data = { is_manager: boolean; settings: Settings; buckets: Bucket[]; gates: Gate[] };

const WEIGHTS: { key: keyof Settings; label: string }[] = [
  { key: 'w_value', label: 'Value' }, { key: 'w_fit', label: 'Fit with goals' }, { key: 'w_urgency', label: 'Urgency' },
  { key: 'w_risk', label: 'Low risk' }, { key: 'w_effort', label: 'Low effort' }
];

function SetupApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [settings, setSettings] = useState<Settings | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(() => {
    rpc<Data>('projects', 'pf_overview').then((d) => { setData(d); setSettings(d.settings); setError(''); }).catch((e) => setError(e.message));
  }, []);
  useEffect(() => { load(); }, [load]);

  const call = (fn: string, args: Record<string, unknown>, done: string) => run(async () => {
    try { await rpc('projects', fn, args); toast.success(done); load(); } catch (e) { toast.error((e as Error).message); }
  });
  const saveSettings = (e: FormEvent) => { e.preventDefault(); if (settings) call('pf_save_settings', { p_settings: settings }, 'Scoring saved'); };
  const can = !!data?.is_manager;
  const targetSum = (data?.buckets || []).reduce((n, b) => n + Number(b.target_pct), 0);

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Portfolio set-up</h1>
          <p className="muted">How projects are scored, the buckets you plan spend in, the stages every idea passes through, and how many hours the team can give each month.</p>
        </div>
        <div className="row-actions"><Link href="/dashboard/projects/portfolio" className="button ghost">Back to portfolio</Link></div>
      </div>
      <ErrorNotice message={error} onRetry={load} />
      {!data || !settings ? (error ? null : <SkeletonTable rows={4} columns={3} />) : (
        <>
          {!can && <p className="muted">Only managers can change these. You can see them.</p>}
          {can && data.buckets.length === 0 && data.gates.length === 0 && (
            <div className="card">
              <EmptyState icon="inbox" title="Start with our suggestions" line="Three buckets (grow, run, fix) and four stages (idea, business case, build, launch). You can change them after."
                action={{ label: 'Add suggestions', onClick: () => call('pf_seed_defaults', {}, 'Suggestions added') }} />
            </div>
          )}

          <form className="card stack" onSubmit={saveSettings}>
            <h2>Scoring and capacity</h2>
            <p className="muted small">Each rating is 1 to 5 and is multiplied by its weight (0 to 5). The total becomes a score out of 100. 0 means it does not count.</p>
            <div className="form-grid">
              {WEIGHTS.map((w) => (
                <label key={w.key}>{w.label} weight
                  <input type="number" min={0} max={5} step={1} disabled={!can} value={settings[w.key]}
                    onChange={(e) => setSettings({ ...settings, [w.key]: Math.max(0, Math.min(5, Number(e.target.value) || 0)) })} />
                </label>
              ))}
              <label>Team hours available each month
                <input type="number" min={0} step={10} disabled={!can} value={settings.monthly_capacity_hours}
                  onChange={(e) => setSettings({ ...settings, monthly_capacity_hours: Math.max(0, Number(e.target.value) || 0) })} />
              </label>
            </div>
            {can && <div className="form-actions"><button type="submit" disabled={busy}>Save scoring</button></div>}
          </form>

          <div className="card table-wrap">
            <h2>Investment buckets</h2>
            <p className={`small ${Math.round(targetSum) === 100 || data.buckets.length === 0 ? 'muted' : ''}`}>Targets add up to {Math.round(targetSum)}%{Math.round(targetSum) !== 100 && data.buckets.length ? ', aim for 100%' : ''}.</p>
            <table>
              <thead><tr><th scope="col">Name</th><th scope="col" className="num">Target share of spend</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {data.buckets.map((b) => <BucketRow key={b.id} bucket={b} can={can} busy={busy} call={call} />)}
                {can && <BucketRow bucket={null} can={can} busy={busy} call={call} />}
              </tbody>
            </table>
          </div>

          <div className="card table-wrap">
            <h2>Stages</h2>
            <p className="muted small">Every item moves through these in order. At each one a manager decides go, hold or stop, and the decision is kept.</p>
            <table>
              <thead><tr><th scope="col" className="num">Order</th><th scope="col">Name</th><th scope="col">Check before moving on</th><th scope="col" className="num">Items here</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {data.gates.map((g) => <GateRow key={g.id} gate={g} can={can} busy={busy} call={call} />)}
                {can && <GateRow gate={null} next={(data.gates[data.gates.length - 1]?.position || 0) + 1} can={can} busy={busy} call={call} />}
              </tbody>
            </table>
          </div>
        </>
      )}
    </div>
  );
}

type Call = (fn: string, args: Record<string, unknown>, done: string) => Promise<unknown>;

function BucketRow({ bucket, can, busy, call }: { bucket: Bucket | null; can: boolean; busy: boolean; call: Call }) {
  const [name, setName] = useState(bucket?.name || '');
  const [target, setTarget] = useState(String(bucket?.target_pct ?? ''));
  const save = () => {
    if (!name.trim()) { toast.error('Give the bucket a name'); return; }
    call('pf_save_bucket', { p_id: bucket?.id || null, p_name: name, p_target: Number(target) || 0 }, bucket ? 'Bucket saved' : 'Bucket added')
      .then(() => { if (!bucket) { setName(''); setTarget(''); } });
  };
  return (
    <tr>
      <td><input aria-label="Bucket name" maxLength={80} disabled={!can} placeholder={bucket ? '' : 'New bucket'} value={name} onChange={(e) => setName(e.target.value)} /></td>
      <td className="num"><input aria-label="Target percent" type="number" min={0} max={100} disabled={!can} value={target} onChange={(e) => setTarget(e.target.value)} /></td>
      <td className="row-actions">
        {can && <button type="button" className="small" disabled={busy} onClick={save}>{bucket ? 'Save' : 'Add'}</button>}
        {can && bucket && <button type="button" className="small ghost" disabled={busy}
          onClick={() => window.confirm(`Delete ${bucket.name}? Items in it keep going without a bucket.`) && call('pf_delete_bucket', { p_id: bucket.id }, 'Bucket deleted')}>Delete</button>}
      </td>
    </tr>
  );
}

function GateRow({ gate, next, can, busy, call }: { gate: Gate | null; next?: number; can: boolean; busy: boolean; call: Call }) {
  const [position, setPosition] = useState(String(gate?.position ?? next ?? 1));
  const [name, setName] = useState(gate?.name || '');
  const [checklist, setChecklist] = useState(gate?.checklist || '');
  useEffect(() => { if (!gate && next) setPosition(String(next)); }, [gate, next]);
  const save = () => {
    if (!name.trim()) { toast.error('Give the stage a name'); return; }
    call('pf_save_gate', { p_id: gate?.id || null, p_position: Number(position) || 1, p_name: name, p_checklist: checklist }, gate ? 'Stage saved' : 'Stage added')
      .then(() => { if (!gate) { setName(''); setChecklist(''); } });
  };
  return (
    <tr>
      <td className="num"><input aria-label="Order" type="number" min={1} max={20} disabled={!can} value={position} onChange={(e) => setPosition(e.target.value)} style={{ width: 64 }} /></td>
      <td><input aria-label="Stage name" maxLength={80} disabled={!can} placeholder={gate ? '' : 'New stage'} value={name} onChange={(e) => setName(e.target.value)} /></td>
      <td><input aria-label="Check before moving on" maxLength={2000} disabled={!can} value={checklist} onChange={(e) => setChecklist(e.target.value)} /></td>
      <td className="num">{gate ? gate.items : ''}</td>
      <td className="row-actions">
        {can && <button type="button" className="small" disabled={busy} onClick={save}>{gate ? 'Save' : 'Add'}</button>}
        {can && gate && <button type="button" className="small ghost" disabled={busy}
          onClick={() => window.confirm(`Delete the ${gate.name} stage? Items at it are left without a stage.`) && call('pf_delete_gate', { p_id: gate.id }, 'Stage deleted')}>Delete</button>}
      </td>
    </tr>
  );
}
