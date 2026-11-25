import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { rpc } from '@/lib/db';
import { confirmDialog } from '@/components/ConfirmDialog';

// Succession planning: key roles, who could step into each, how ready they are, and a 9-box of
// performance (from the latest completed appraisal unless set by hand) against potential.
// Private HR data: only HR admins and line managers (for their own reporting line) can open it.
export default function Succession() {
  return <AppShell><SuccessionApp /></AppShell>;
}

type Successor = {
  id: string; employee_id: string; name: string; job_title: string | null; readiness: string; flight_risk: string;
  performance: number | null; potential: number; development_note: string | null; appraisal_rating: number | null;
};
type Role = {
  id: string; title: string; incumbent_id: string | null; incumbent: string | null; incumbent_job: string | null; criticality: string;
  incumbent_flight_risk: string | null; notes: string | null; is_active: boolean; can_edit: boolean; successors: Successor[];
};
type Person = { id: string; name: string; job_title: string | null; appraisal_rating: number | null };
type Data = { is_admin: boolean; roles: Role[]; people: Person[] };

const READINESS: Record<string, string> = { now: 'Ready now', '1_2_years': 'Ready in 1-2 years', '3_plus_years': 'Ready in 3+ years' };
const RISK: Record<string, string> = { low: 'Low', medium: 'Medium', high: 'High' };
const LEVEL = ['', 'Low', 'Medium', 'High'];
const BOX: Record<string, string> = {
  '3-3': 'Future leader', '3-2': 'High performer', '3-1': 'Trusted expert',
  '2-3': 'Rising star', '2-2': 'Core player', '2-1': 'Solid contributor',
  '1-3': 'Rough diamond', '1-2': 'Inconsistent', '1-1': 'Needs support'
};

// Appraisal ratings run 1-5; the 9-box uses three bands
const perfFromRating = (r: number | null) => (r == null ? null : r <= 2 ? 1 : r === 3 ? 2 : 3);
const perfOf = (s: Successor) => s.performance ?? perfFromRating(s.appraisal_rating);

function SuccessionApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [view, setView] = useState('roles');
  const [roleForm, setRoleForm] = useState<any | null>(null);
  const [succForm, setSuccForm] = useState<any | null>(null);
  const [busy, setBusy] = useState(false);

  const load = async () => {
    try { setData(await rpc<Data>('hr', 'succession_overview')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const run = async (fn: () => Promise<any>, done: string) => {
    setBusy(true);
    try { await fn(); toast.success(done); await load(); return true; }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); return false; }
    finally { setBusy(false); }
  };

  if (!data) return <div className="stack"><HrNav />{error ? <ErrorNotice title="Could not open succession plans" message={error} onRetry={load} /> : <><SkeletonStats count={4} /><SkeletonTable rows={4} columns={4} /></>}</div>;

  const active = data.roles.filter((r) => r.is_active);
  const noCover = active.filter((r) => !r.successors.some((s) => s.readiness === 'now'));
  const atRisk = active.filter((r) => r.incumbent_flight_risk === 'high');
  const everyone = active.flatMap((r) => r.successors.map((s) => ({ ...s, role: r.title })));

  const saveRole = (e: FormEvent) => {
    e.preventDefault();
    run(() => rpc('hr', 'key_role_save', { p_data: roleForm }), roleForm.id ? 'Role saved' : 'Key role added').then((ok) => ok && setRoleForm(null));
  };
  const saveSucc = (e: FormEvent) => {
    e.preventDefault();
    run(() => rpc('hr', 'successor_save', { p_data: succForm }), 'Successor saved').then((ok) => ok && setSuccForm(null));
  };
  const blankSucc = (role: Role) => ({ role_id: role.id, role_title: role.title, employee_id: '', readiness: '1_2_years', flight_risk: 'low', performance: '', potential: '2', development_note: '' });

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Succession</h1>
          <p className="muted">Key roles, who could step into each one and how ready they are. Only HR admins and managers see this page.</p>
        </div>
        <button className="primary" onClick={() => setRoleForm({ title: '', incumbent_id: '', criticality: 'high', incumbent_flight_risk: '', notes: '' })}>Add key role</button>
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">Key roles</div><div className="stat-value">{active.length}</div></div>
        <div className="card"><div className="stat-label">No one ready now</div><div className="stat-value">{noCover.length}</div><div className="muted small">roles without a ready-now successor</div></div>
        <div className="card"><div className="stat-label">Holder may leave</div><div className="stat-value">{atRisk.length}</div><div className="muted small">high flight risk</div></div>
        <div className="card"><div className="stat-label">Successors named</div><div className="stat-value">{everyone.length}</div></div>
      </div>

      {active.length > 0 && <Segmented label="View" value={view} onChange={(v: string) => setView(v)} options={[{ value: 'roles', label: 'Key roles' }, { value: 'grid', label: '9-box' }]} />}

      {data.roles.length === 0 ? (
        <div className="card"><EmptyState icon="team" title="No key roles yet" line="Add the roles your business could not run without, then name who could step in." /></div>
      ) : view === 'grid' ? (
        <NineBox people={everyone} />
      ) : (
        data.roles.map((r) => (
          <section key={r.id} className={`card stack ${r.is_active ? '' : 'muted'}`} aria-label={r.title}>
            <div className="page-head">
              <div>
                <h2 style={{ margin: 0 }}>{r.title} {!r.is_active && <span className="badge closed">Archived</span>}</h2>
                <p className="muted small" style={{ margin: 0 }}>
                  Held by {r.incumbent || 'nobody (vacant)'}{r.incumbent_job ? ` · ${r.incumbent_job}` : ''} · {RISK[r.criticality]} importance
                  {r.incumbent_flight_risk ? ` · flight risk ${RISK[r.incumbent_flight_risk].toLowerCase()}` : ''}
                </p>
                {r.notes && <p className="small" style={{ margin: '4px 0 0' }}>{r.notes}</p>}
              </div>
              {r.can_edit && (
                <div className="actions">
                  <button className="ghost small" onClick={() => setRoleForm({ id: r.id, title: r.title, incumbent_id: r.incumbent_id || '', criticality: r.criticality, incumbent_flight_risk: r.incumbent_flight_risk || '', notes: r.notes || '', is_active: r.is_active })}>Edit</button>
                  <button className="ghost small" disabled={busy} onClick={() => run(() => rpc('hr', 'key_role_save', { p_data: { id: r.id, title: r.title, incumbent_id: r.incumbent_id || '', criticality: r.criticality, incumbent_flight_risk: r.incumbent_flight_risk || '', notes: r.notes || '', is_active: !r.is_active } }), r.is_active ? 'Role archived' : 'Role restored')}>{r.is_active ? 'Archive' : 'Restore'}</button>
                  {r.is_active && <button className="small" onClick={() => setSuccForm(blankSucc(r))}>Name a successor</button>}
                </div>
              )}
            </div>
            {r.successors.length === 0 ? (
              <p className="muted small">No successors named yet.</p>
            ) : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Successor</th><th>Readiness</th><th>Flight risk</th><th>Performance</th><th>Potential</th><th>Development</th><th /></tr></thead>
                  <tbody>
                    {r.successors.map((s) => {
                      const perf = perfOf(s);
                      return (
                        <tr key={s.id}>
                          <td>{s.name}{s.job_title && <span className="muted small" style={{ display: 'block' }}>{s.job_title}</span>}</td>
                          <td><span className={`badge ${s.readiness === 'now' ? 'done' : ''}`}>{READINESS[s.readiness]}</span></td>
                          <td>{RISK[s.flight_risk]}</td>
                          <td>{perf ? LEVEL[perf] : '—'}{s.performance == null && s.appraisal_rating != null && <span className="muted small" style={{ display: 'block' }}>appraisal {s.appraisal_rating}/5</span>}</td>
                          <td>{LEVEL[s.potential]}</td>
                          <td className="small">{s.development_note || <span className="muted">—</span>}</td>
                          <td className="num">
                            {r.can_edit && (
                              <>
                                <button className="ghost small" onClick={() => setSuccForm({ role_id: r.id, role_title: r.title, employee_id: s.employee_id, readiness: s.readiness, flight_risk: s.flight_risk, performance: s.performance ? String(s.performance) : '', potential: String(s.potential), development_note: s.development_note || '' })}>Edit</button>
                                <button className="ghost small" disabled={busy} onClick={async () => { if ((await confirmDialog(`Take ${s.name} off the plan for ${r.title}?`))) run(() => rpc('hr', 'successor_remove', { p_successor: s.id }), 'Successor removed'); }}>Remove</button>
                              </>
                            )}
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
            )}
          </section>
        ))
      )}

      {roleForm && (
        <Modal title={roleForm.id ? `Edit ${roleForm.title}` : 'Add a key role'} onClose={() => setRoleForm(null)}>
          <form className="stack" onSubmit={saveRole}>
            <label>Role<input required maxLength={120} placeholder="Head of Finance" value={roleForm.title} onChange={(e) => setRoleForm({ ...roleForm, title: e.target.value })} /></label>
            <label>Held by now
              <select value={roleForm.incumbent_id} onChange={(e) => setRoleForm({ ...roleForm, incumbent_id: e.target.value })}>
                <option value="">{data.is_admin ? 'Nobody (vacant)' : 'Choose a person'}</option>
                {data.people.map((p) => <option key={p.id} value={p.id}>{p.name}{p.job_title ? ` · ${p.job_title}` : ''}</option>)}
              </select>
            </label>
            <label>How important is this role
              <select value={roleForm.criticality} onChange={(e) => setRoleForm({ ...roleForm, criticality: e.target.value })}>
                <option value="high">High</option><option value="medium">Medium</option><option value="low">Low</option>
              </select>
            </label>
            <label>Chance the holder leaves
              <select value={roleForm.incumbent_flight_risk} onChange={(e) => setRoleForm({ ...roleForm, incumbent_flight_risk: e.target.value })}>
                <option value="">Not assessed</option><option value="low">Low</option><option value="medium">Medium</option><option value="high">High</option>
              </select>
            </label>
            <label>Notes<textarea maxLength={2000} rows={3} value={roleForm.notes} onChange={(e) => setRoleForm({ ...roleForm, notes: e.target.value })} /></label>
            <div className="form-actions"><button type="button" onClick={() => setRoleForm(null)}>Cancel</button><button className="primary" disabled={busy}>Save role</button></div>
          </form>
        </Modal>
      )}

      {succForm && (
        <Modal title={`Successor for ${succForm.role_title}`} onClose={() => setSuccForm(null)}>
          <form className="stack" onSubmit={saveSucc}>
            <label>Person
              <select required value={succForm.employee_id} onChange={(e) => setSuccForm({ ...succForm, employee_id: e.target.value })}>
                <option value="">Choose a person</option>
                {data.people.map((p) => <option key={p.id} value={p.id}>{p.name}{p.job_title ? ` · ${p.job_title}` : ''}{p.appraisal_rating ? ` · appraisal ${p.appraisal_rating}/5` : ''}</option>)}
              </select>
            </label>
            <label>Readiness
              <select value={succForm.readiness} onChange={(e) => setSuccForm({ ...succForm, readiness: e.target.value })}>
                {Object.entries(READINESS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </label>
            <label>Flight risk
              <select value={succForm.flight_risk} onChange={(e) => setSuccForm({ ...succForm, flight_risk: e.target.value })}>
                {Object.entries(RISK).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </label>
            <label>Performance
              <select value={succForm.performance} onChange={(e) => setSuccForm({ ...succForm, performance: e.target.value })}>
                <option value="">Use the latest appraisal</option><option value="1">Low</option><option value="2">Medium</option><option value="3">High</option>
              </select>
            </label>
            <label>Potential
              <select value={succForm.potential} onChange={(e) => setSuccForm({ ...succForm, potential: e.target.value })}>
                <option value="1">Low</option><option value="2">Medium</option><option value="3">High</option>
              </select>
            </label>
            <label>Development note<textarea maxLength={3000} rows={3} placeholder="What they need to be ready, for example lead the budget round next year" value={succForm.development_note} onChange={(e) => setSuccForm({ ...succForm, development_note: e.target.value })} /></label>
            <div className="form-actions"><button type="button" onClick={() => setSuccForm(null)}>Cancel</button><button className="primary" disabled={busy}>Save successor</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

function NineBox({ people }: { people: (Successor & { role: string })[] }) {
  const unplaced = people.filter((p) => perfOf(p) == null);
  return (
    <div className="card stack">
      <p className="muted small" style={{ margin: 0 }}>Potential runs bottom to top, performance left to right. Performance comes from the latest completed appraisal unless it was set by hand.</p>
      <div role="table" aria-label="9-box" style={{ display: 'grid', gridTemplateColumns: 'repeat(3, minmax(0, 1fr))', gap: 8 }}>
        {[3, 2, 1].map((pot) => [1, 2, 3].map((perf) => {
          const here = people.filter((p) => p.potential === pot && perfOf(p) === perf);
          return (
            <div key={`${pot}-${perf}`} role="cell" className="card" style={{ minHeight: 96, padding: 10 }}>
              <div className="stat-label">{BOX[`${perf}-${pot}`]}</div>
              <div className="muted small">Performance {LEVEL[perf].toLowerCase()} · potential {LEVEL[pot].toLowerCase()}</div>
              <ul style={{ listStyle: 'none', padding: 0, margin: '6px 0 0' }}>
                {here.map((p) => <li key={p.id} className="small"><strong>{p.name}</strong> <span className="muted">for {p.role}</span></li>)}
              </ul>
            </div>
          );
        }))}
      </div>
      {unplaced.length > 0 && <p className="muted small">Not placed yet (no appraisal and no performance set): {unplaced.map((p) => p.name).join(', ')}.</p>}
    </div>
  );
}
