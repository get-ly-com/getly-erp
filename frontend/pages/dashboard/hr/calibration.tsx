import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Pill, Stat, day, openRow } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

// Calibration: HR checks ratings across managers for one review cycle, on a 9-box of performance against
// potential. Every change needs a reason and is logged. Closing locks it. Server side: hr.calibration_* (7002).
export default function Calibration() {
  return <AppShell><CalibrationApp /></AppShell>;
}

type Person = {
  id: string; name: string; job_title: string; department: string | null; reviewer: string | null;
  appraisal: 'self_review' | 'manager_review' | 'completed'; manager_rating: number | null; self_rating: number | null;
  calibrated: number | null; rating: number | null; potential: number | null; potential_set: boolean;
  note: string | null; changes: number; box: string | null;
};
type Data = {
  cycle_id: string | null; cycles: { id: string; name: string; status: string }[];
  session: { id: string; name: string; status: 'open' | 'closed'; closed_at: string | null } | null;
  people: Person[];
  spread: { before: Record<string, number> | null; after: Record<string, number> | null };
  log: { at: string; employee: string; from_rating: number | null; to_rating: number; from_potential: number | null; to_potential: number | null; reason: string }[];
};

const POTENTIAL = ['', 'Low', 'Medium', 'High'];
const BOX: Record<string, string> = {
  '3-3': 'Star', '3-2': 'High performer', '3-1': 'Trusted expert',
  '2-3': 'Rising star', '2-2': 'Core player', '2-1': 'Solid contributor',
  '1-3': 'Rough diamond', '1-2': 'Inconsistent', '1-1': 'Needs support'
};

function Page({ actions, children }: { actions?: ReactNode; children: ReactNode }) {
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div><h1>Calibration</h1><p className="muted">Check ratings are fair across managers before they are final. Move people on the 9-box; every change needs a reason.</p></div>
        {actions && <div className={g.actions}>{actions}</div>}
      </div>
      {children}
    </div>
  );
}

function Spread({ label, counts, total }: { label: string; counts: Record<string, number> | null; total: number }) {
  return (
    <div>
      <div className="muted small">{label}</div>
      <div style={{ display: 'flex', gap: 4, alignItems: 'flex-end', height: 60 }}>
        {[1, 2, 3, 4, 5].map((r) => {
          const n = counts?.[String(r)] || 0;
          return (
            <div key={r} style={{ flex: 1, textAlign: 'center' }} title={`${n} rated ${r}`}>
              <div style={{ height: total ? Math.max(2, (44 * n) / total) : 2, background: 'var(--accent, #4f6bed)', borderRadius: 3 }} />
              <div className="small">{r}<span className="muted"> ({n})</span></div>
            </div>
          );
        })}
      </div>
    </div>
  );
}

function CalibrationApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [cycle, setCycle] = useState('');
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Person | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('hr', 'calibration_board', { p_cycle: cycle || null })); setError(''); } catch (err: any) { setError(err.message); }
  }, [cycle]);
  useEffect(() => { load(); }, [load]);

  const toggleLock = (close: boolean) => run(async () => {
    if (!data?.cycle_id) return;
    try { await rpc('hr', 'calibration_close', { p_cycle: data.cycle_id, p_close: close }); toast.success(close ? 'Calibration closed' : 'Calibration reopened'); load(); }
    catch (err: any) { toast.error('That did not go through', { detail: err.message }); }
  });

  if (!data) return <Page>{error ? <ErrorNotice message={error} onRetry={load} /> : <><SkeletonStats count={4} /><SkeletonTable rows={6} /></>}</Page>;
  if (!data.cycle_id) {
    return <Page><div className="card"><EmptyState icon="chart" title="No review cycle yet" line="Start a review cycle under Appraisals. Once managers have rated people, calibrate here." /></div></Page>;
  }

  const locked = data.session?.status === 'closed';
  const manage = canEdit && !locked;
  const rated = data.people.filter((p) => p.rating !== null);
  const moved = data.people.filter((p) => p.calibrated !== null && p.calibrated !== p.manager_rating).length;
  const noPotential = data.people.filter((p) => p.potential === null).length;
  const waiting = data.people.filter((p) => p.appraisal === 'self_review').length;
  const actions = (
    <>
      <label className="small">Cycle{' '}
        <select value={cycle || data.cycle_id} onChange={(e) => setCycle(e.target.value)}>
          {data.cycles.map((c) => <option key={c.id} value={c.id}>{c.name}{c.status === 'closed' ? ' (closed)' : ''}</option>)}
        </select>
      </label>
      {canEdit && data.session && (locked
        ? <button className="small" disabled={busy} onClick={() => toggleLock(false)}>Reopen</button>
        : <button className="small primary" disabled={busy} onClick={() => toggleLock(true)}>Close and lock</button>)}
    </>
  );

  return (
    <Page actions={actions}>
      {locked && <p className="notice">Calibration was closed{data.session?.closed_at ? ` on ${day(data.session.closed_at)}` : ''}. Ratings are locked; reopen to change them.</p>}
      <div className="stats">
        <Stat label="People in the cycle" value={data.people.length} note={waiting ? `${waiting} still on self review` : undefined} />
        <Stat label="Rated" value={rated.length} tone={rated.length === data.people.length ? 'good' : 'warn'} />
        <Stat label="Moved in calibration" value={moved} />
        <Stat label="Potential not set" value={noPotential} tone={noPotential ? 'warn' : 'good'} note={noPotential ? 'They don’t show on the 9-box' : undefined} />
      </div>

      <div className="card">
        <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 24 }}>
          <Spread label="Manager ratings" counts={data.spread.before} total={rated.length} />
          <Spread label="After calibration" counts={data.spread.after} total={rated.length} />
        </div>
      </div>

      <div className="card">
        <h3>9-box</h3>
        <p className="muted small">Up: more potential. Right: better performance (ratings 1-2, 3, 4-5).</p>
        <div role="table" aria-label="9-box" style={{ display: 'grid', gridTemplateColumns: 'repeat(3, minmax(0, 1fr))', gap: 8 }}>
          {[3, 2, 1].flatMap((pot) => [1, 2, 3].map((perf) => {
            const key = `${perf}-${pot}`;
            const inBox = data.people.filter((p) => p.box === key);
            return (
              <div key={key} role="cell" className="card" style={{ minHeight: 90, margin: 0 }}>
                <div className="small"><strong>{BOX[key]}</strong> <span className="muted">({inBox.length})</span></div>
                {inBox.map((p) => (
                  <button key={p.id} className="small" style={{ margin: '4px 4px 0 0' }} disabled={!manage || p.appraisal === 'self_review'} onClick={() => setEditing(p)}>{p.name}</button>
                ))}
              </div>
            );
          }))}
        </div>
      </div>

      <div className="card table-wrap">
        {data.people.length === 0 ? <EmptyState compact icon="users" title="Nobody in this cycle" line="Add people to the cycle under Appraisals." /> : (
          <table>
            <thead><tr><th>Person</th><th>Reviewer</th><th className="num">Self</th><th className="num">Manager</th><th className="num">Calibrated</th><th>Potential</th><th>Box</th></tr></thead>
            <tbody>
              {data.people.map((p) => (
                <tr key={p.id} {...(manage && p.appraisal !== 'self_review' ? openRow(() => setEditing(p)) : {})}>
                  <td className="wrap"><strong>{p.name}</strong><div className="muted small">{[p.job_title, p.department].filter(Boolean).join(' · ') || '-'}</div></td>
                  <td className="small">{p.reviewer || '-'}</td>
                  <td className="num">{p.self_rating ?? '-'}</td>
                  <td className="num">{p.manager_rating ?? (p.appraisal === 'self_review' ? <span className="muted small">waiting</span> : '-')}</td>
                  <td className="num">{p.calibrated !== null ? (
                    <Pill tone={p.manager_rating === null || p.calibrated === p.manager_rating ? 'good' : 'warn'}>{p.calibrated}</Pill>) : '-'}</td>
                  <td className="small">{p.potential ? POTENTIAL[p.potential] : '-'}{p.potential && !p.potential_set ? <span className="muted"> (from Succession)</span> : null}</td>
                  <td className="small">{p.box ? BOX[p.box] : '-'}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {data.log.length > 0 && (
        <div className="card">
          <h3>Changes</h3>
          <ul className={g.list}>
            {data.log.map((l, i) => (
              <li key={i}><strong>{l.employee}</strong>: rating {l.from_rating ?? '-'} to {l.to_rating}
                {l.to_potential !== l.from_potential ? `, potential ${l.from_potential ? POTENTIAL[l.from_potential] : '-'} to ${l.to_potential ? POTENTIAL[l.to_potential] : '-'}` : ''}
                <div className="muted small">{l.reason} · {day(l.at)}</div></li>
            ))}
          </ul>
        </div>
      )}

      {editing && data.cycle_id && <AdjustForm person={editing} cycle={data.cycle_id} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
    </Page>
  );
}

function AdjustForm({ person, cycle, onClose, onSaved }: { person: Person; cycle: string; onClose: () => void; onSaved: () => void }) {
  const [rating, setRating] = useState(String(person.rating ?? 3));
  const [potential, setPotential] = useState(String(person.potential ?? 2));
  const [reason, setReason] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    if (!reason.trim()) { setError('Say why you are making this change.'); return; }
    run(async () => {
      try {
        await rpc('hr', 'calibration_set', { p_cycle: cycle, p_employee: person.id, p_rating: Number(rating), p_potential: Number(potential), p_reason: reason.trim() });
        toast.success('Saved'); onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Calibrate ${person.name}`} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <p className="muted small" style={{ margin: 0 }}>Manager rated {person.manager_rating ?? 'nothing yet'}{person.reviewer ? ` (${person.reviewer})` : ''}{person.self_rating ? `, self rating ${person.self_rating}` : ''}.</p>
        <div className="form-grid">
          <label>Rating<select value={rating} onChange={(e) => setRating(e.target.value)}>
            {[1, 2, 3, 4, 5].map((r) => <option key={r} value={r}>{r}</option>)}
          </select></label>
          <label>Potential<select value={potential} onChange={(e) => setPotential(e.target.value)}>
            {[1, 2, 3].map((r) => <option key={r} value={r}>{POTENTIAL[r]}</option>)}
          </select></label>
        </div>
        <label>Why<textarea rows={3} maxLength={500} value={reason} onChange={(e) => setReason(e.target.value)} placeholder="What the group agreed, and the evidence" /></label>
        {error && <ErrorNotice message={error} />}
        <div className={g.actions}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button type="submit" className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}
