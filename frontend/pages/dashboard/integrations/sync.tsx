import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import IntegrationsNav, { IntegrationsLoading, OnlyManagers } from '@/components/IntegrationsNav';
import { toast } from '@/components/Toast';
import {
  CatalogueItem, DIRECTION_LABEL, ENTITY_LABEL, FieldMap, OUR_FIELDS, RULE_LABEL, RUN_STATUS, SCHEDULE_LABEL, SyncJob,
  TRANSFORM_LABEL, when
} from '@/lib/dataSync';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Data sync: pick a system from the catalogue, say what to sync, how often, and who wins a clash.
// Map our fields to theirs. Runs, clashes and retries are on the Sync history page.

export default function SyncPage() {
  return <AppShell><Sync /></AppShell>;
}

type Data = { catalogue: CatalogueItem[]; jobs: SyncJob[] };
type Draft = Omit<SyncJob, 'id' | 'next_run_at' | 'last_run' | 'open_conflicts' | 'waiting_retries'> & { id?: string };

const blankDraft = (c: CatalogueItem): Draft => ({
  name: `${c.name} ${ENTITY_LABEL[c.entities[0]]?.toLowerCase() || c.entities[0]}`, connector: c.key, entity: c.entities[0],
  direction: c.directions[0], schedule: 'daily', run_at_hour: 2, conflict_rule: 'newest_wins', active: true,
  maps: [{ our_field: 'external_id', their_field: 'id', transform: 'none', is_key: true }]
});

function Sync() {
  const account = useAccount();
  const manager = account?.role === 'owner' || account?.role === 'admin';
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [draft, setDraft] = useState<Draft | null>(null);
  const [search, setSearch] = useState('');
  const busy = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('planning', 'sync_hub')); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { if (account?.tenantId && manager) load(); }, [account?.tenantId, manager, load]);

  const shown = useMemo(() => {
    const q = search.trim().toLowerCase();
    return (data?.catalogue || []).filter((c) => !q || `${c.name} ${c.category}`.toLowerCase().includes(q));
  }, [data, search]);

  if (account && !manager) return <div className="stack"><IntegrationsNav /><div className="page-head"><h1>Data sync</h1></div><OnlyManagers /></div>;
  if (!data) return <div className="stack"><IntegrationsNav />{error ? <ErrorNotice message={error} onRetry={load} /> : <IntegrationsLoading />}</div>;

  const catalogueName = (key: string) => data.catalogue.find((c) => c.key === key)?.name || key;

  const runNow = (job: SyncJob) => busy.run(async () => {
    try { await rpc('planning', 'sync_run_now', { p_id: job.id }); toast.success('Queued to run', { detail: 'It starts within a few minutes.' }); load(); }
    catch (err: any) { toast.error('Could not start it', { detail: err.message }); }
  });
  const remove = async (job: SyncJob) => {
    if (!(await confirmDialog(`Delete the sync "${job.name}"? Its history, clashes and retries go too. Records already synced stay.`))) return;
    busy.run(async () => {
      try { await rpc('planning', 'sync_job_delete', { p_id: job.id }); toast.success('Sync deleted'); load(); }
      catch (err: any) { toast.error('Not deleted', { detail: err.message }); }
    });
  };

  return (
    <div className="stack">
      <IntegrationsNav />
      <div className="page-head">
        <div><h1>Data sync</h1><p className="muted">Keep records the same in ErpJoy and the other systems you use.</p></div>
        <Link href="/dashboard/integrations/sync-log" className="button">Sync history</Link>
      </div>

      <section className="card">
        <h2>Your syncs</h2>
        {data.jobs.length === 0 ? (
          <EmptyState icon="integrations" title="No syncs yet" line="Pick a system below to set up your first one." compact />
        ) : (
          <table>
            <thead><tr><th>Sync</th><th>What</th><th>How often</th><th>If both sides changed</th><th>Last run</th><th className="num">Waiting</th><th /></tr></thead>
            <tbody>
              {data.jobs.map((job) => {
                const [label, pill] = job.last_run ? RUN_STATUS[job.last_run.status] || [job.last_run.status, 'draft'] : ['Never run', 'draft'];
                return (
                  <tr key={job.id}>
                    <td><strong>{job.name}</strong><div className="muted">{catalogueName(job.connector)}{job.active ? '' : ' · paused'}</div></td>
                    <td>{ENTITY_LABEL[job.entity] || job.entity}<div className="muted">{DIRECTION_LABEL[job.direction]}</div></td>
                    <td>{SCHEDULE_LABEL[job.schedule]}{['daily', 'weekly'].includes(job.schedule) ? ` at ${job.run_at_hour}:00 UTC` : ''}
                      <div className="muted">Next: {job.active ? when(job.next_run_at) : 'paused'}</div></td>
                    <td>{RULE_LABEL[job.conflict_rule]}</td>
                    <td><span className={`badge ${pill}`}>{label}</span>{job.last_run && <div className="muted">{when(job.last_run.finished_at || job.last_run.queued_at)}</div>}</td>
                    <td className="num">
                      {job.open_conflicts > 0 && <div><Link href="/dashboard/integrations/sync-log#clashes">{job.open_conflicts} clash{job.open_conflicts === 1 ? '' : 'es'}</Link></div>}
                      {job.waiting_retries > 0 && <div><Link href="/dashboard/integrations/sync-log#retries">{job.waiting_retries} to retry</Link></div>}
                      {!job.open_conflicts && !job.waiting_retries && '—'}
                    </td>
                    <td className="num">
                      <button className="small" disabled={busy.busy} onClick={() => runNow(job)}>Run now</button>{' '}
                      <button className="small" onClick={() => setDraft({ ...job, maps: job.maps.map((m) => ({ ...m })) })}>Edit</button>{' '}
                      <button className="small danger" disabled={busy.busy} onClick={() => remove(job)}>Delete</button>
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        )}
      </section>

      <section className="card">
        <div className="page-head"><h2>Systems you can sync with</h2>
          <input type="search" placeholder="Search systems" value={search} onChange={(e) => setSearch(e.target.value)} aria-label="Search systems" /></div>
        {shown.length === 0 ? <EmptyState icon="search" title="No system matches" line="Try another name, or use Any REST API." compact /> : (
          <table>
            <thead><tr><th>System</th><th>Type</th><th>Can sync</th><th>You will need</th><th /></tr></thead>
            <tbody>
              {shown.map((c) => (
                <tr key={c.key}>
                  <td><strong>{c.name}</strong></td>
                  <td>{c.category}</td>
                  <td>{c.entities.map((e) => ENTITY_LABEL[e] || e).join(', ')}<div className="muted">{c.directions.map((d) => DIRECTION_LABEL[d]).join(' · ')}</div></td>
                  <td>{c.how}</td>
                  <td className="num"><button className="small" onClick={() => setDraft(blankDraft(c))}>Set up sync</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </section>

      {draft && <SyncEditor draft={draft} catalogue={data.catalogue} onClose={() => setDraft(null)} onSaved={() => { setDraft(null); load(); }} />}
    </div>
  );
}

function SyncEditor({ draft: start, catalogue, onClose, onSaved }: { draft: Draft; catalogue: CatalogueItem[]; onClose: () => void; onSaved: () => void }) {
  const [d, setD] = useState<Draft>(start);
  const busy = useSubmit();
  const system = catalogue.find((c) => c.key === d.connector);
  const set = <K extends keyof Draft>(key: K, value: Draft[K]) => setD((prev) => ({ ...prev, [key]: value }));
  const setMap = (i: number, patch: Partial<FieldMap>) =>
    setD((prev) => ({ ...prev, maps: prev.maps.map((m, j) => (j === i ? { ...m, ...patch } : patch.is_key ? { ...m, is_key: false } : m)) }));
  const ourFields = OUR_FIELDS[d.entity] || [];

  const save = () => busy.run(async () => {
    if (!d.name.trim()) { toast.error('Give the sync a name'); return; }
    const maps = d.maps.filter((m) => m.our_field.trim() && m.their_field.trim());
    if (maps.length && !maps.some((m) => m.is_key)) { toast.error('Pick a match field', { detail: 'One field is used to pair records up, like an ID or email.' }); return; }
    try {
      await rpc('planning', 'sync_job_save', { p_job: { ...d, maps } });
      toast.success(d.id ? 'Sync saved' : 'Sync set up');
      onSaved();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  return (
    <Drawer open title={d.id ? 'Edit sync' : `Sync with ${system?.name || ''}`} subtitle={system?.how ? `You will need: ${system.how}` : undefined}
      onClose={onClose} width={640}
      footer={<div className="form-actions"><button onClick={onClose}>Cancel</button><button className="primary" disabled={busy.busy} onClick={save}>{busy.busy ? 'Saving…' : 'Save'}</button></div>}>
      <div className="stack">
        <label>Name<input value={d.name} maxLength={120} onChange={(e) => set('name', e.target.value)} /></label>
        <label>What to sync
          <select value={d.entity} onChange={(e) => set('entity', e.target.value)}>
            {(system?.entities || []).map((e) => <option key={e} value={e}>{ENTITY_LABEL[e] || e}</option>)}
          </select></label>
        <label>Direction
          <select value={d.direction} onChange={(e) => set('direction', e.target.value)}>
            {(system?.directions || []).map((x) => <option key={x} value={x}>{DIRECTION_LABEL[x]}</option>)}
          </select></label>
        <label>How often
          <select value={d.schedule} onChange={(e) => set('schedule', e.target.value)}>
            {Object.entries(SCHEDULE_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select></label>
        {['daily', 'weekly'].includes(d.schedule) && (
          <label>At (UTC hour)
            <select value={d.run_at_hour} onChange={(e) => set('run_at_hour', Number(e.target.value))}>
              {Array.from({ length: 24 }, (_, h) => <option key={h} value={h}>{`${h}:00`}</option>)}
            </select></label>
        )}
        <label>If a record changed on both sides
          <select value={d.conflict_rule} onChange={(e) => set('conflict_rule', e.target.value)}>
            {Object.entries(RULE_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select></label>
        <label className="check"><input type="checkbox" checked={d.active} onChange={(e) => set('active', e.target.checked)} /> Turned on</label>

        <h3>Field matching</h3>
        <p className="muted">Say which of our fields matches which of theirs. Tick the one field that pairs records up, like an ID or email.</p>
        <datalist id="our-fields">{ourFields.map((f) => <option key={f} value={f} />)}</datalist>
        <table>
          <thead><tr><th>Our field</th><th>Their field</th><th>Change it how</th><th>Match</th><th /></tr></thead>
          <tbody>
            {d.maps.map((m, i) => (
              <tr key={i}>
                <td><input list="our-fields" value={m.our_field} maxLength={80} aria-label="Our field" onChange={(e) => setMap(i, { our_field: e.target.value })} /></td>
                <td><input value={m.their_field} maxLength={120} aria-label="Their field" onChange={(e) => setMap(i, { their_field: e.target.value })} /></td>
                <td><select value={m.transform} aria-label="Change it how" onChange={(e) => setMap(i, { transform: e.target.value })}>
                  {Object.entries(TRANSFORM_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                </select></td>
                <td><input type="radio" name="match-field" checked={m.is_key} aria-label="Match field" onChange={() => setMap(i, { is_key: true })} /></td>
                <td><button className="small" onClick={() => set('maps', d.maps.filter((_, j) => j !== i))}>Remove</button></td>
              </tr>
            ))}
          </tbody>
        </table>
        <div>
          <button className="small" disabled={d.maps.length >= 100}
            onClick={() => set('maps', [...d.maps, { our_field: '', their_field: '', transform: 'none', is_key: d.maps.length === 0 }])}>Add a field</button>{' '}
          {ourFields.length > 0 && (
            <button className="small" onClick={() => set('maps', [
              ...d.maps,
              ...ourFields.filter((f) => !d.maps.some((m) => m.our_field === f)).map((f) => ({ our_field: f, their_field: f, transform: 'none', is_key: false }))
            ])}>Add the usual fields</button>
          )}
        </div>
      </div>
    </Drawer>
  );
}
