import { useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav from '@/components/InventoryNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

// "Staff needed": match pick tasks to the people on shift, by zone and hours.
// POST /api/inventory/labour-plans/preview, POST /api/inventory/labour-plans, GET /api/inventory/labour-plans/:id

type Task = { id: string; zone: string; standard_minutes: string };
type Worker = { id: string; hours_available: string; zones: string };

const REASONS: Record<string, string> = {
  missing_id: 'No name or reference',
  missing_zone: 'No zone',
  invalid_minutes: 'Minutes must be zero or more',
  no_skilled_worker: 'Nobody on shift works this zone',
  over_capacity: 'Not enough hours left in this zone',
  duplicate_worker: 'Person listed twice',
  invalid_hours: 'Hours must be zero or more',
  invalid_zones: 'Zones are missing'
};

const reason = (code: string) => REASONS[code] || code;

export default function Labour() {
  return <AppShell><LabourApp /></AppShell>;
}

function LabourApp() {
  const [tasks, setTasks] = useState<Task[]>([{ id: '', zone: '', standard_minutes: '' }]);
  const [workers, setWorkers] = useState<Worker[]>([{ id: '', hours_available: '8', zones: '' }]);
  const [utilisation, setUtilisation] = useState('85');
  const [name, setName] = useState('');
  const [plan, setPlan] = useState<any>(null);
  const [savedId, setSavedId] = useState('');
  const [lookupId, setLookupId] = useState('');
  const [saved, setSaved] = useState<any>(null);
  const [loadingSaved, setLoadingSaved] = useState(false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const changed = () => { setPlan(null); setSavedId(''); };
  const setTask = (i: number, patch: Partial<Task>) => { setTasks(tasks.map((row, j) => (j === i ? { ...row, ...patch } : row))); changed(); };
  const setWorker = (i: number, patch: Partial<Worker>) => { setWorkers(workers.map((row, j) => (j === i ? { ...row, ...patch } : row))); changed(); };

  const body = () => ({
    utilisation: Number(utilisation) / 100,
    tasks: tasks.map((row) => ({ id: row.id.trim(), zone: row.zone, standard_minutes: Number(row.standard_minutes || 0) })),
    workers: workers.map((row) => ({
      id: row.id.trim(),
      hours_available: Number(row.hours_available || 0),
      zones: row.zones.split(',').map((zone) => zone.trim()).filter(Boolean)
    }))
  });

  const preview = () => run(async () => {
    try {
      setPlan(await api.post('/api/inventory/labour-plans/preview', body()));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  });

  const save = () => run(async () => {
    try {
      const result = await api.post('/api/inventory/labour-plans', { ...body(), name: name.trim() });
      setPlan(result);
      setSavedId(result.id);
      setError('');
      toast.success('Staff plan saved', { detail: `${result.assignments.length} tasks given out` });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const open = async (id: string) => {
    setLoadingSaved(true);
    try {
      setSaved(await api.get(`/api/inventory/labour-plans/${encodeURIComponent(id.trim())}`));
      setError('');
    } catch (err: any) {
      setSaved(null);
      setError(err.message);
    } finally {
      setLoadingSaved(false);
    }
  };

  const util = Number(utilisation);
  const ready = tasks.some((row) => row.id.trim()) && workers.some((row) => row.id.trim()) && util > 0 && util <= 100;

  return (
    <div className="stack">
      <PageHead title="Staff needed" line="See whether the people on shift can cover today's pick work in each zone, and who does what." />
      <InventoryNav />
      {error && <ErrorNotice message={error} />}

      <div className="card stack">
        <h2>Work to do</h2>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Task</th><th>Zone</th><th>Minutes</th><th /></tr></thead>
            <tbody>
              {tasks.map((row, i) => (
                <tr key={i}>
                  <td><input aria-label="Task" value={row.id} placeholder="Pick SO-1001" onChange={(e) => setTask(i, { id: e.target.value })} /></td>
                  <td><input aria-label="Zone" value={row.zone} placeholder="A" onChange={(e) => setTask(i, { zone: e.target.value })} /></td>
                  <td><input aria-label="Minutes" type="number" min="0" value={row.standard_minutes} onChange={(e) => setTask(i, { standard_minutes: e.target.value })} style={{ width: 90 }} /></td>
                  <td><button type="button" className="small ghost" disabled={tasks.length === 1} onClick={() => { setTasks(tasks.filter((_, j) => j !== i)); changed(); }}>Remove</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <div><button type="button" className="small" onClick={() => setTasks([...tasks, { id: '', zone: '', standard_minutes: '' }])}>Add a task</button></div>

        <h2>People on shift</h2>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Name</th><th>Hours</th><th>Zones they work (comma separated)</th><th /></tr></thead>
            <tbody>
              {workers.map((row, i) => (
                <tr key={i}>
                  <td><input aria-label="Name" value={row.id} placeholder="Sam" onChange={(e) => setWorker(i, { id: e.target.value })} /></td>
                  <td><input aria-label="Hours" type="number" min="0" step="0.25" value={row.hours_available} onChange={(e) => setWorker(i, { hours_available: e.target.value })} style={{ width: 80 }} /></td>
                  <td><input aria-label="Zones" value={row.zones} placeholder="A, B" onChange={(e) => setWorker(i, { zones: e.target.value })} /></td>
                  <td><button type="button" className="small ghost" disabled={workers.length === 1} onClick={() => { setWorkers(workers.filter((_, j) => j !== i)); changed(); }}>Remove</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <div className="report-filters">
          <button type="button" className="small" onClick={() => setWorkers([...workers, { id: '', hours_available: '8', zones: '' }])}>Add a person</button>
          <label>Time actually picking (%)<input type="number" min="1" max="100" value={utilisation} onChange={(e) => { setUtilisation(e.target.value); changed(); }} /></label>
        </div>
        <div className="form-actions"><button type="button" className="primary" disabled={busy || !ready} onClick={preview}>Preview plan</button></div>
      </div>

      {plan && (
        <div className="card stack" aria-live="polite">
          <h2>{savedId ? 'Saved plan' : 'Preview'}</h2>
          {plan.zones.length === 0 ? <EmptyState compact icon="inbox" title="No work planned" line="Add tasks with a zone and minutes." /> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Zone</th><th>Hours of work</th><th>Hours available</th><th>Given out</th><th>Not covered</th></tr></thead>
                <tbody>
                  {plan.zones.map((z: any) => (
                    <tr key={z.zone}><td>{z.zone}</td><td>{z.plannedHours}</td><td>{z.skilledCapacityHours}</td><td>{z.assignedHours}</td>
                      <td>{z.overCapacity ? <span className="badge low">{z.unassignedHours} h short</span> : '—'}</td></tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          {plan.workers.length > 0 && (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Person</th><th>Usable hours</th><th>Given</th><th>Spare</th></tr></thead>
                <tbody>{plan.workers.map((w: any) => <tr key={w.id}><td>{w.id}</td><td>{w.capacityHours}</td><td>{w.assignedHours}</td><td>{w.idleHours}</td></tr>)}</tbody>
              </table>
            </div>
          )}
          {plan.assignments.length > 0 && (
            <details><summary>Who does what ({plan.assignments.length})</summary>
              <ul>{plan.assignments.map((a: any, i: number) => <li key={i}>{a.taskId} ({a.zone}): {a.workerId}, {a.hours} h</li>)}</ul>
            </details>
          )}
          {(plan.unassigned.length > 0 || plan.issues.length > 0) && (
            <>
              <h3>Not covered</h3>
              <ul>
                {plan.unassigned.map((u: any, i: number) => <li key={`t${i}`}>{u.taskId ?? 'Unnamed task'}: {reason(u.reason)}</li>)}
                {plan.issues.map((u: any, i: number) => <li key={`w${i}`}>{u.id ?? 'Unnamed person'}: {reason(u.reason)}</li>)}
              </ul>
            </>
          )}
          {!savedId ? (
            <div className="report-filters">
              <label>Plan name<input value={name} placeholder="Tuesday early shift" onChange={(e) => setName(e.target.value)} /></label>
              <button type="button" className="primary" disabled={busy || !name.trim() || !ready} onClick={save}>Save plan</button>
            </div>
          ) : <p className="muted small">Plan reference: {savedId}</p>}
        </div>
      )}

      <div className="card stack">
        <h2>Open a saved plan</h2>
        <div className="report-filters">
          <label>Plan reference<input value={lookupId} onChange={(e) => setLookupId(e.target.value)} /></label>
          <button type="button" disabled={!lookupId.trim() || loadingSaved} onClick={() => open(lookupId)}>Open</button>
        </div>
        {loadingSaved ? <SkeletonTable rows={3} columns={4} /> : saved && (
          saved.assignments.length === 0 ? <EmptyState compact icon="inbox" title="This plan has no tasks" /> : (
            <div className="table-wrap">
              <p><strong>{saved.name}</strong></p>
              <table>
                <thead><tr><th>Zone</th><th>Task</th><th>Person</th><th>Hours</th></tr></thead>
                <tbody>
                  {saved.assignments.map((row: any) => (
                    <tr key={row.id}><td>{row.zone}</td><td>{row.task_id}</td><td>{row.worker_id || <span className="muted">{reason(row.reason)}</span>}</td><td>{row.hours}</td></tr>
                  ))}
                </tbody>
              </table>
            </div>
          )
        )}
      </div>
    </div>
  );
}
