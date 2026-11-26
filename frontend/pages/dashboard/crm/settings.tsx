import { SkeletonTable } from '@/components/Skeleton';
import EmptyState from '@/components/EmptyState';
import styles from '@/styles/crm.module.css';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import { toast } from '@/components/Toast';
import CustomFieldSettings from '@/components/CustomFieldSettings';
import EmailSettings from '@/components/EmailSettings';
import LeadSettings from '@/components/LeadSettings';
import { LostReasonSettings, TagSettings } from '@/components/TagSettings';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import ErrorNotice from '@/components/ErrorNotice';
import { confirmDialog } from '@/components/ConfirmDialog';

const blankPipeline = {
  name: '',
  stages: [
    { name: 'New', probability: 10, kind: 'open' },
    { name: 'Won', probability: 100, kind: 'won' },
    { name: 'Lost', probability: 0, kind: 'lost' }
  ]
};

export default function Settings() {
  return <AppShell><SettingsApp /></AppShell>;
}

function SettingsApp() {
  const [pipelines, setPipelines] = useState<any[]>([]);
  const [editing, setEditing] = useState<any>(null);
  const [error, setError] = useState('');
  const [loaded, setLoaded] = useState(false);
  // Finished actions show as a toast
  const setNotice = (message: string) => { if (message) toast.success(message.replace(/\.$/, '')); };

  const load = async () => {
    try {
      setPipelines(await api.get('/api/crm/pipelines'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoaded(true);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const open = (pipeline: any) => {
    setError('');
    setEditing({ ...pipeline, stages: [...pipeline.stages].sort((a: any, b: any) => a.position - b.position) });
  };

  const setStage = (index: number, field: string, value: unknown) =>
    setEditing({ ...editing, stages: editing.stages.map((stage: any, i: number) => (i === index ? { ...stage, [field]: value } : stage)) });

  const moveStage = (index: number, by: number) => {
    const stages = [...editing.stages];
    const [stage] = stages.splice(index, 1);
    stages.splice(index + by, 0, stage);
    setEditing({ ...editing, stages });
  };

  const { busy, run } = useSubmit();
  const save = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const stages = editing.stages.map((stage: any) => ({ ...stage, rot_days: stage.kind === 'open' ? stage.rot_days ?? '' : '' }));
        await api.post('/api/crm/pipelines', { id: editing.id, name: editing.name, stages });
        setEditing(null);
        setNotice('Pipeline saved.');
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const remove = (pipeline: any) => run(async () => {
    if (!(await confirmDialog(`Delete ${pipeline.name}?`))) return;
    try {
      await api.delete(`/api/crm/pipelines/${pipeline.id}`);
      setNotice('Pipeline deleted.');
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <div className="stack">
      <CrmNav />
      <div className="page-head">
        <h1>CRM settings</h1>
        <button className="primary" onClick={() => open(blankPipeline)}>New pipeline</button>
      </div>

      <p className="muted">Each stage's chance of winning drives the weighted forecast. A deal goes stale when nothing has happened on it for the stage's number of days (14 if left blank); stale deals are marked on the pipeline. Only owners and admins can change these settings.</p>

      <ErrorNotice message={error} onRetry={load} />

      {!loaded && !error && <SkeletonTable rows={4} columns={4} />}
      {loaded && !error && pipelines.length === 0 && !editing && (
        <div className="card"><EmptyState icon="deal" title="No pipeline yet" line="Add the stages your deals move through. The board and forecast use them." action={{ label: 'New pipeline', onClick: () => open(blankPipeline) }} /></div>
      )}

      {pipelines.map((pipeline) => (
        <div className="card table-wrap" key={pipeline.id}>
          <div className="page-head">
            <h2>{pipeline.name}{pipeline.is_default && <span className="badge"> default</span>}</h2>
            <div className="row-actions">
              <button aria-label={`Edit ${pipeline.name}`} onClick={() => open(pipeline)}>Edit</button>
              {!pipeline.is_default && <button disabled={busy} className="danger" aria-label={`Delete ${pipeline.name}`} onClick={() => remove(pipeline)}>Delete</button>}
            </div>
          </div>
          <table>
            <thead><tr><th>Stage</th><th className={styles.hideSm}>Type</th><th className="num">Chance</th><th className="num">Stale after</th></tr></thead>
            <tbody>
              {[...pipeline.stages].sort((a: any, b: any) => a.position - b.position).map((stage: any) => (
                <tr key={stage.id}><td>{stage.name}</td><td className={styles.hideSm}>{stage.kind}</td><td className="num">{stage.probability}%</td><td className="num">{stage.kind === 'open' ? `${stage.rot_days || 14} days` : '—'}</td></tr>
              ))}
            </tbody>
          </table>
        </div>
      ))}

      {editing && (
        <form className="card" onSubmit={save} aria-label={editing.id ? `Edit ${editing.name}` : 'New pipeline'}>
          <h2>{editing.id ? `Edit ${editing.name}` : 'New pipeline'}</h2>
          <label>Name<input required value={editing.name} onChange={(e) => setEditing({ ...editing, name: e.target.value })} /></label>
          <div className="stage-line with-stale stage-line-head muted"><span>Stage</span><span>Type</span><span>Chance %</span><span>Stale after days</span></div>
          <div className="lines">
            {editing.stages.map((stage: any, index: number) => (
              <div className="stage-line with-stale" key={stage.id || index}>
                <input required aria-label={`Stage ${index + 1} name`} value={stage.name} onChange={(e) => setStage(index, 'name', e.target.value)} />
                <select aria-label={`Stage ${index + 1} type`} value={stage.kind} onChange={(e) => setStage(index, 'kind', e.target.value)}>
                  <option value="open">Open</option>
                  <option value="won">Won</option>
                  <option value="lost">Lost</option>
                </select>
                <input required aria-label={`Stage ${index + 1} chance of winning, percent`} type="number" min="0" max="100" value={stage.probability} onChange={(e) => setStage(index, 'probability', e.target.value)} />
                <input aria-label={`Stage ${index + 1} days before a deal goes stale`} title="Days before a deal goes stale (blank means 14)" placeholder="14 days" type="number" min="1" max="365" disabled={stage.kind !== 'open'} value={stage.kind === 'open' ? stage.rot_days ?? '' : ''} onChange={(e) => setStage(index, 'rot_days', e.target.value)} />
                <button type="button" aria-label={`Move stage ${index + 1} up`} disabled={index === 0} onClick={() => moveStage(index, -1)}>↑</button>
                <button type="button" aria-label={`Move stage ${index + 1} down`} disabled={index === editing.stages.length - 1} onClick={() => moveStage(index, 1)}>↓</button>
                <button type="button" aria-label={`Remove stage ${index + 1}`} onClick={() => setEditing({ ...editing, stages: editing.stages.filter((_: any, i: number) => i !== index) })}>×</button>
              </div>
            ))}
          </div>
          <button type="button" onClick={() => setEditing({ ...editing, stages: [...editing.stages, { name: '', probability: 50, kind: 'open' }] })}>Add stage</button>
          <div className="form-actions">
            <button disabled={busy} aria-busy={busy || undefined} className="primary">{busy ? 'Saving…' : 'Save pipeline'}</button>
            <button type="button" onClick={() => setEditing(null)}>Cancel</button>
          </div>
        </form>
      )}

      <TagSettings />
      <LostReasonSettings />
      <LeadSettings />
      <EmailSettings />
      <CustomFieldSettings />
    </div>
  );
}
