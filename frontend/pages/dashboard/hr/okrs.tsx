import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// OKRs: objectives for the company, a team or a person, each measured by up to five key results.
// Server side: hr.okr_* in migration 8120. Status is worked out by rules and explained in plain words.
export default function Okrs() {
  return <AppShell><OkrApp /></AppShell>;
}

type Level = 'company' | 'team' | 'person';
type KeyResult = { id: string; title: string; start_value: number; target_value: number; current_value: number; unit: string | null; progress: number };
type Objective = {
  id: string; title: string; level: Level; owner_id: string | null; owner: string | null; parent_id: string | null;
  period_start: string; period_end: string; closed: boolean; score: number; expected: number;
  status: 'no_results' | 'done' | 'behind' | 'at_risk' | 'on_track'; why: string; can_edit: boolean; key_results: KeyResult[];
};
type Data = { is_admin: boolean; me: string | null; people: { id: string; name: string }[]; objectives: Objective[] };
type ObjForm = { id?: string; title: string; level: Level; owner_employee_id: string; parent_id: string; period_start: string; period_end: string };
type KrForm = { id?: string; objective_id: string; title: string; start_value: string; target_value: string; current_value: string; unit: string };

const STATUS: Record<Objective['status'], { label: string; badge: string }> = {
  on_track: { label: 'On track', badge: 'paid' },
  at_risk: { label: 'At risk', badge: 'draft' },
  behind: { label: 'Behind', badge: 'overdue' },
  done: { label: 'Done', badge: 'paid' },
  no_results: { label: 'No key results', badge: 'draft' }
};
const LEVELS: Record<Level, string> = { company: 'Company', team: 'Team', person: 'Person' };

const quarter = () => {
  const now = new Date();
  const q = Math.floor(now.getMonth() / 3);
  const start = new Date(Date.UTC(now.getFullYear(), q * 3, 1));
  const end = new Date(Date.UTC(now.getFullYear(), q * 3 + 3, 0));
  return { start: start.toISOString().slice(0, 10), end: end.toISOString().slice(0, 10) };
};

function OkrApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [view, setView] = useState<'all' | Level | 'mine'>('all');
  const [objForm, setObjForm] = useState<ObjForm | null>(null);
  const [krForm, setKrForm] = useState<KrForm | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(() => {
    setError('');
    rpc<Data>('hr', 'okr_overview').then(setData).catch((err) => setError(err.message));
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = (name: string, params: Record<string, unknown>, done: string, after?: () => void) => run(async () => {
    try {
      await rpc('hr', name, params);
      toast.success(done);
      after?.();
      load();
    } catch (err: any) {
      toast.error(err.message || 'That did not save');
    }
  });

  const saveObjective = (e: FormEvent) => {
    e.preventDefault();
    if (objForm) save('okr_objective_save', { p_data: objForm }, 'Objective saved', () => setObjForm(null));
  };
  const saveKr = (e: FormEvent) => {
    e.preventDefault();
    if (krForm) save('okr_key_result_save', { p_data: krForm }, 'Key result saved', () => setKrForm(null));
  };
  const removeObjective = (o: Objective) => {
    if (window.confirm(`Delete "${o.title}" and its key results?`)) save('okr_objective_delete', { p_id: o.id }, 'Objective deleted');
  };
  const removeKr = (k: KeyResult) => {
    if (window.confirm(`Delete the key result "${k.title}"?`)) save('okr_key_result_delete', { p_id: k.id }, 'Key result deleted', () => setKrForm(null));
  };

  const all = data?.objectives || [];
  const shown = all.filter((o) => view === 'all' || (view === 'mine' ? o.owner_id === data?.me : o.level === view));
  const titleOf = (id: string | null) => all.find((o) => o.id === id)?.title;
  const average = all.length ? Math.round(all.reduce((sum, o) => sum + Number(o.score), 0) / all.length) : 0;
  const behind = all.filter((o) => o.status === 'behind' || o.status === 'at_risk').length;
  const newObjective = () => {
    const q = quarter();
    setObjForm({ title: '', level: data?.is_admin ? 'company' : 'person', owner_employee_id: data?.me || '', parent_id: '', period_start: q.start, period_end: q.end });
  };

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>OKRs</h1>
          <p className="muted">Objectives and the key results that measure them. Link a person&apos;s objective to the company one it supports.</p>
        </div>
        <button className="primary" onClick={newObjective}>New objective</button>
      </div>

      {error ? <ErrorNotice message={error} onRetry={load} /> : !data ? <><SkeletonStats count={3} /><SkeletonTable rows={4} columns={4} /></> : (
        <>
          <div className="stats">
            <div className="card"><div className="stat-label">Objectives</div><div className="stat-value">{all.length}</div></div>
            <div className="card"><div className="stat-label">Average progress</div><div className="stat-value">{average}%</div></div>
            <div className="card"><div className="stat-label">At risk or behind</div><div className="stat-value">{behind}</div></div>
          </div>
          <div className="report-filters">
            <Segmented label="Show objectives" value={view} onChange={setView} options={[
              { value: 'all', label: `All ${all.length}` },
              { value: 'company', label: 'Company' },
              { value: 'team', label: 'Team' },
              { value: 'person', label: 'People' },
              { value: 'mine', label: 'Mine', disabled: !data.me }
            ]} />
          </div>

          {shown.length === 0 ? (
            <div className="card">
              <EmptyState icon="flag" title={all.length ? 'Nothing matches' : 'No objectives yet'}
                line={all.length ? 'Try another filter.' : 'Start with one company objective for this quarter, then add two or three key results that show it worked.'}
                action={all.length ? { label: 'Show all', onClick: () => setView('all') } : { label: 'New objective', onClick: newObjective }} />
            </div>
          ) : shown.map((o) => (
            <div className="card" key={o.id}>
              <div className="page-head">
                <div>
                  <h3>{o.title}</h3>
                  <p className="muted small">
                    {LEVELS[o.level]}{o.owner ? ` · ${o.owner}` : ''} · {o.period_start} to {o.period_end}
                    {o.parent_id && titleOf(o.parent_id) ? ` · supports "${titleOf(o.parent_id)}"` : ''}
                  </p>
                </div>
                <div>
                  <span className={`badge ${STATUS[o.status].badge}`}>{STATUS[o.status].label}</span>{' '}
                  <strong>{Math.round(o.score)}%</strong>
                </div>
              </div>
              <p className="muted small">Why: {o.why}</p>
              {o.key_results.length > 0 && (
                <div className="table-wrap">
                  <table>
                    <thead><tr><th>Key result</th><th>Start</th><th>Now</th><th>Target</th><th>Progress</th>{o.can_edit && <th />}</tr></thead>
                    <tbody>
                      {o.key_results.map((k) => (
                        <tr key={k.id}>
                          <td className="wrap">{k.title}</td>
                          <td>{k.start_value}{k.unit ? ` ${k.unit}` : ''}</td>
                          <td>{k.current_value}{k.unit ? ` ${k.unit}` : ''}</td>
                          <td>{k.target_value}{k.unit ? ` ${k.unit}` : ''}</td>
                          <td>{Math.round(k.progress)}%</td>
                          {o.can_edit && <td><button onClick={() => setKrForm({ id: k.id, objective_id: o.id, title: k.title, start_value: String(k.start_value), target_value: String(k.target_value), current_value: String(k.current_value), unit: k.unit || '' })}>Update</button></td>}
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
              {o.can_edit && (
                <div className="actions">
                  <button onClick={() => removeObjective(o)} disabled={busy}>Delete</button>
                  <button onClick={() => setObjForm({ id: o.id, title: o.title, level: o.level, owner_employee_id: o.owner_id || '', parent_id: o.parent_id || '', period_start: o.period_start, period_end: o.period_end })}>Edit</button>
                  {o.key_results.length < 5 && <button className="primary" onClick={() => setKrForm({ objective_id: o.id, title: '', start_value: '0', target_value: '', current_value: '', unit: '' })}>Add key result</button>}
                </div>
              )}
            </div>
          ))}
        </>
      )}

      {objForm && data && (
        <form className="card" onSubmit={saveObjective}>
          <h3>{objForm.id ? 'Edit objective' : 'New objective'}</h3>
          <div className="form-grid">
            <label style={{ gridColumn: '1 / -1' }}>What do you want to achieve?<input required maxLength={200} placeholder="Make customers happier" value={objForm.title} onChange={(e) => setObjForm({ ...objForm, title: e.target.value })} /></label>
            <label>For<select value={objForm.level} onChange={(e) => setObjForm({ ...objForm, level: e.target.value as Level })}>
              {data.is_admin && <option value="company">The company</option>}
              {data.is_admin && <option value="team">A team</option>}
              <option value="person">A person</option>
            </select></label>
            <label>Owner<select value={objForm.owner_employee_id} onChange={(e) => setObjForm({ ...objForm, owner_employee_id: e.target.value })}>
              <option value="">{objForm.level === 'person' ? 'Me' : 'No one in particular'}</option>
              {data.people.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select></label>
            <label>Supports<select value={objForm.parent_id} onChange={(e) => setObjForm({ ...objForm, parent_id: e.target.value })}>
              <option value="">Nothing above it</option>
              {all.filter((o) => o.id !== objForm.id && o.level !== 'person').map((o) => <option key={o.id} value={o.id}>{o.title}</option>)}
            </select></label>
            <label>From<input type="date" required value={objForm.period_start} onChange={(e) => setObjForm({ ...objForm, period_start: e.target.value })} /></label>
            <label>To<input type="date" required value={objForm.period_end} onChange={(e) => setObjForm({ ...objForm, period_end: e.target.value })} /></label>
          </div>
          <div className="actions"><button type="button" onClick={() => setObjForm(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
        </form>
      )}

      {krForm && (
        <form className="card" onSubmit={saveKr}>
          <h3>{krForm.id ? 'Update key result' : 'New key result'}</h3>
          <p className="muted small">Lower can be better too: start at 40 and aim for 10.</p>
          <div className="form-grid">
            <label style={{ gridColumn: '1 / -1' }}>How will you measure it?<input required maxLength={200} placeholder="Repeat orders" value={krForm.title} onChange={(e) => setKrForm({ ...krForm, title: e.target.value })} /></label>
            <label>Starting value<input type="number" step="any" required value={krForm.start_value} onChange={(e) => setKrForm({ ...krForm, start_value: e.target.value })} /></label>
            <label>Target<input type="number" step="any" required value={krForm.target_value} onChange={(e) => setKrForm({ ...krForm, target_value: e.target.value })} /></label>
            <label>Where it is now<input type="number" step="any" value={krForm.current_value} onChange={(e) => setKrForm({ ...krForm, current_value: e.target.value })} /></label>
            <label>Unit<input maxLength={30} placeholder="%" value={krForm.unit} onChange={(e) => setKrForm({ ...krForm, unit: e.target.value })} /></label>
          </div>
          <div className="actions">
            {krForm.id && <button type="button" onClick={() => { const k = all.flatMap((o) => o.key_results).find((x) => x.id === krForm.id); if (k) removeKr(k); }}>Delete</button>}
            <button type="button" onClick={() => setKrForm(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button>
          </div>
        </form>
      )}
    </div>
  );
}
