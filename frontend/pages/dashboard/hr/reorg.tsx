import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Pill, Stat, day, num, todayIso } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Org planning / reorgs: draft a scenario, move people (manager, department, position, pay) and seats (reports to,
// department, budget) in a sandbox, compare the org chart before and after with the cost change, then apply it all
// on one date. Applying writes dated job-history changes and updates positions.
// Server side: hr.reorg_list / reorg_save / reorg_delete / reorg_move_save / reorg_move_delete / reorg_preview / reorg_apply (7021).
export default function Reorg() {
  return <AppShell><ReorgApp /></AppShell>;
}

type Scenario = { id: string; name: string; effective_date: string; note: string | null; status: 'draft' | 'applied'; created_at: string; applied_at: string | null; moves: number };
type PersonRow = {
  id: string; name: string; job_title: string | null; moved: boolean;
  manager_before: string | null; manager_after: string | null;
  department_before: string | null; department_after: string | null; department_before_name: string | null; department_after_name: string | null;
  position_before: string | null; position_after: string | null; cost_before: number; cost_after: number;
};
type Seat = {
  id: string; position_number: number; title: string | null; moved: boolean; status: string; employee_id: string | null;
  reports_to_before: string | null; reports_to_after: string | null; department_before: string | null; department_after: string | null;
  budget_before: number | null; budget_after: number | null;
};
type Move = {
  id: string; kind: 'person' | 'seat'; employee_id: string | null; position_id: string | null; new_manager_id: string | null;
  new_department_id: string | null; new_position_id: string | null; new_reports_to_id: string | null; new_pay_amount: number | null; new_budget_amount: number | null;
};
type Preview = {
  scenario: Scenario; moves: Move[]; people: PersonRow[]; seats: Seat[]; departments: { id: string; name: string }[];
  cost: { pay_before: number; pay_after: number; pay_change: number; seats_before: number; seats_after: number; seat_change: number };
  problems: { kind: string; text: string }[];
};

function Page({ children, actions }: { children: ReactNode; actions?: ReactNode }) {
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div><h1>Reorg planning</h1><p className="muted">Try out a new structure in a draft, see the org chart and cost before and after, then apply it on one date.</p></div>
        {actions}
      </div>
      {children}
    </div>
  );
}

const signed = (n: number) => `${n > 0 ? '+' : ''}${num(n, 0)}`;

function ReorgApp() {
  const canWrite = useAccount()?.canEdit !== false;
  const [list, setList] = useState<Scenario[] | null>(null);
  const [error, setError] = useState('');
  const [selected, setSelected] = useState<string | null>(null);
  const [editing, setEditing] = useState<Scenario | 'new' | null>(null);

  const load = useCallback(async () => {
    try { setList(await rpc<Scenario[]>('hr', 'reorg_list')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const newButton = canWrite ? <button className="primary" onClick={() => setEditing('new')}>New scenario</button> : undefined;
  if (!list) return <Page>{error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonTable rows={6} />}</Page>;

  return (
    <Page actions={newButton}>
      {list.length === 0 ? (
        <div className="card"><EmptyState icon="users" title="No reorg scenarios yet" line="Start a draft to move people and seats without changing anything until you apply it." /></div>
      ) : (
        <div className="card">
          <table>
            <thead><tr><th>Scenario</th><th>Takes effect</th><th>Moves</th><th>Status</th><th /></tr></thead>
            <tbody>
              {list.map((s) => (
                <tr key={s.id}>
                  <td><strong>{s.name}</strong>{s.note && <div className="muted small">{s.note}</div>}</td>
                  <td>{day(s.effective_date)}</td>
                  <td>{s.moves}</td>
                  <td>{s.status === 'applied' ? <Pill tone="good">Applied {s.applied_at ? day(s.applied_at) : ''}</Pill> : <Pill tone="info">Draft</Pill>}</td>
                  <td style={{ textAlign: 'right' }}><button className={selected === s.id ? 'small primary' : 'small'} onClick={() => setSelected(s.id)}>Open</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {selected && <ScenarioView key={selected} id={selected} canWrite={canWrite} onEdit={setEditing} onChanged={load} onDeleted={() => { setSelected(null); load(); }} />}
      {editing && <ScenarioForm scenario={editing === 'new' ? null : editing} onClose={() => setEditing(null)}
        onSaved={(id) => { setEditing(null); setSelected(id); load(); }} />}
    </Page>
  );
}

function ScenarioForm({ scenario, onClose, onSaved }: { scenario: Scenario | null; onClose: () => void; onSaved: (id: string) => void }) {
  const [name, setName] = useState(scenario?.name || '');
  const [date, setDate] = useState(scenario?.effective_date || todayIso());
  const [note, setNote] = useState(scenario?.note || '');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      const id = await rpc<string>('hr', 'reorg_save', { p_id: scenario?.id || null, p_data: { name, effective_date: date, note } });
      toast.success(scenario ? 'Scenario saved' : 'Draft started'); onSaved(id);
    } catch (err: any) { toast.error('That did not go through', { detail: err.message }); }
  }); };
  return (
    <Modal title={scenario ? 'Edit scenario' : 'New reorg scenario'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <label>Name<input value={name} onChange={(e) => setName(e.target.value)} maxLength={120} required /></label>
        <label>Takes effect on<input type="date" value={date} onChange={(e) => setDate(e.target.value)} required /></label>
        <label>Note<textarea value={note} onChange={(e) => setNote(e.target.value)} maxLength={1000} rows={3} /></label>
        <div className="row"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function ScenarioView({ id, canWrite, onEdit, onChanged, onDeleted }: {
  id: string; canWrite: boolean; onEdit: (s: Scenario) => void; onChanged: () => void; onDeleted: () => void;
}) {
  const [data, setData] = useState<Preview | null>(null);
  const [error, setError] = useState('');
  const [moving, setMoving] = useState<'person' | 'seat' | null>(null);
  const [confirming, setConfirming] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Preview>('hr', 'reorg_preview', { p_id: id })); setError(''); } catch (err: any) { setError(err.message); }
  }, [id]);
  useEffect(() => { load(); }, [load]);

  if (!data) return error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonTable rows={6} />;
  const s = data.scenario;
  const draft = s.status === 'draft' && canWrite;
  const nameOf = (pid: string | null) => data.people.find((p) => p.id === pid)?.name || '—';
  const deptOf = (did: string | null) => data.departments.find((d) => d.id === did)?.name || '—';
  const seatOf = (sid: string | null) => { const x = data.seats.find((t) => t.id === sid); return x ? `#${x.position_number} ${x.title || ''}` : '—'; };
  const changed = () => { load(); onChanged(); };

  const removeMove = (m: Move) => run(async () => {
    try { await rpc('hr', 'reorg_move_delete', { p_id: m.id }); toast.success('Move removed'); changed(); }
    catch (err: any) { toast.error('Couldn’t remove it', { detail: err.message }); }
  });
  const remove = () => run(async () => {
    if (!window.confirm(`Delete the draft “${s.name}”?`)) return;
    try { await rpc('hr', 'reorg_delete', { p_id: s.id }); toast.success('Draft deleted'); onDeleted(); }
    catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
  });
  const apply = () => run(async () => {
    try {
      const r = await rpc<{ people: number; seats: number }>('hr', 'reorg_apply', { p_id: s.id });
      toast.success(`Applied: ${r.people} ${r.people === 1 ? 'person' : 'people'}, ${r.seats} seat${r.seats === 1 ? '' : 's'}`);
      setConfirming(false); changed();
    } catch (err: any) { toast.error('That did not go through', { detail: err.message }); }
  });

  const describe = (m: Move) => m.kind === 'person' ? [
    m.new_manager_id && `manager → ${nameOf(m.new_manager_id)}`, m.new_department_id && `department → ${deptOf(m.new_department_id)}`,
    m.new_position_id && `position → ${seatOf(m.new_position_id)}`, m.new_pay_amount !== null && `pay → ${num(m.new_pay_amount, 2)}`
  ].filter(Boolean).join(' · ') : [
    m.new_reports_to_id && `reports to → ${seatOf(m.new_reports_to_id)}`, m.new_department_id && `department → ${deptOf(m.new_department_id)}`,
    m.new_budget_amount !== null && `budget → ${num(m.new_budget_amount, 0)}`
  ].filter(Boolean).join(' · ');

  return (
    <div className="stack">
      <div className="card">
        <div className="row" style={{ justifyContent: 'space-between', flexWrap: 'wrap', gap: 8 }}>
          <div><h2 style={{ margin: 0 }}>{s.name}</h2><p className="muted small">Takes effect {day(s.effective_date)} · {s.status === 'applied' ? 'applied, read only' : 'draft, nothing has changed yet'}</p></div>
          {draft && (
            <div className="row" style={{ gap: 8 }}>
              <button className="small" onClick={() => setMoving('person')}>Move a person</button>
              <button className="small" onClick={() => setMoving('seat')}>Move a seat</button>
              <button className="small" onClick={() => onEdit(s)}>Edit</button>
              <button className="small" disabled={busy} onClick={remove}>Delete</button>
              <button className="small primary" disabled={busy || data.moves.length === 0 || data.problems.length > 0} onClick={() => setConfirming(true)}>Apply…</button>
            </div>
          )}
        </div>
        <div className="stats">
          <Stat label="Moves" value={data.moves.length} />
          <Stat label="Pay per year" value={num(data.cost.pay_after, 0)} note={`${signed(data.cost.pay_change)} vs today`} tone={data.cost.pay_change > 0 ? 'warn' : undefined} />
          <Stat label="Seat budgets" value={num(data.cost.seats_after, 0)} note={`${signed(data.cost.seat_change)} vs today`} tone={data.cost.seat_change > 0 ? 'warn' : undefined} />
        </div>
        {data.problems.length > 0 && (
          <div className="notice" role="alert"><strong>Fix these before applying:</strong>
            <ul>{data.problems.map((p, i) => <li key={i}>{p.text}</li>)}</ul></div>
        )}
      </div>

      <div className="card">
        <h3>Moves</h3>
        {data.moves.length === 0 ? <p className="muted small">No moves yet. Use “Move a person” or “Move a seat”.</p> : (
          <table>
            <tbody>
              {data.moves.map((m) => (
                <tr key={m.id}>
                  <td><Pill tone="muted">{m.kind === 'person' ? 'Person' : 'Seat'}</Pill></td>
                  <td><strong>{m.kind === 'person' ? nameOf(m.employee_id) : seatOf(m.position_id)}</strong></td>
                  <td>{describe(m)}</td>
                  <td style={{ textAlign: 'right' }}>{draft && <button className="small" disabled={busy} onClick={() => removeMove(m)}>Remove</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(320px, 1fr))', gap: 16 }}>
        <div className="card"><h3>Before</h3><OrgTree people={data.people} side="before" /></div>
        <div className="card"><h3>After</h3><OrgTree people={data.people} side="after" /></div>
      </div>

      {moving && <MoveForm kind={moving} data={data} onClose={() => setMoving(null)} onSaved={() => { setMoving(null); changed(); }} />}
      {confirming && (
        <Modal title="Apply this reorg?" onClose={() => setConfirming(false)}>
          <div className="stack">
            <p>Each person move becomes a dated change in job history, effective {day(s.effective_date)}. Seats are updated now.
              {s.effective_date > todayIso() ? ' People’s records change on that date.' : ' People’s records change now.'}</p>
            <p className="muted small">This cannot be undone from here: to reverse it, record new changes in job history.</p>
            <div className="row"><button className="primary" disabled={busy} onClick={apply}>Apply</button><button onClick={() => setConfirming(false)}>Cancel</button></div>
          </div>
        </Modal>
      )}
    </div>
  );
}

function OrgTree({ people, side }: { people: PersonRow[]; side: 'before' | 'after' }) {
  const mgr = (p: PersonRow) => (side === 'before' ? p.manager_before : p.manager_after);
  const dept = (p: PersonRow) => (side === 'before' ? p.department_before_name : p.department_after_name);
  const ids = new Set(people.map((p) => p.id));
  const reports = new Map<string, PersonRow[]>();
  for (const p of people) {
    const key = mgr(p) && ids.has(mgr(p) as string) ? (mgr(p) as string) : '';
    reports.set(key, [...(reports.get(key) || []), p]);
  }
  const branch = (p: PersonRow, seen: Set<string>): ReactNode => {
    if (seen.has(p.id)) return null;
    const next = new Set(seen).add(p.id);
    const kids = reports.get(p.id) || [];
    return (
      <li key={p.id}>
        <span style={p.moved && side === 'after' ? { fontWeight: 600 } : undefined}>{p.name}</span>
        <span className="muted small"> · {p.job_title || 'No title'}{dept(p) ? ` · ${dept(p)}` : ''}</span>
        {p.moved && side === 'after' && <> <Pill tone="info">moved</Pill></>}
        {kids.length > 0 && <ul>{kids.map((k) => branch(k, next))}</ul>}
      </li>
    );
  };
  const tops = reports.get('') || [];
  if (tops.length === 0 && people.length > 0) return <p className="muted small">Everyone reports in a loop here, so there is no top of the chart.</p>;
  return <ul className="small" style={{ maxHeight: 520, overflow: 'auto' }}>{tops.map((p) => branch(p, new Set()))}</ul>;
}

function MoveForm({ kind, data, onClose, onSaved }: { kind: 'person' | 'seat'; data: Preview; onClose: () => void; onSaved: () => void }) {
  const [subject, setSubject] = useState('');
  const [manager, setManager] = useState('');
  const [dept, setDept] = useState('');
  const [seat, setSeat] = useState('');
  const [reportsTo, setReportsTo] = useState('');
  const [amount, setAmount] = useState('');
  const { busy, run } = useSubmit();
  const openSeats = data.seats.filter((t) => t.status === 'active');
  const pick = (v: string) => {
    setSubject(v);
    const m = data.moves.find((x) => (kind === 'person' ? x.employee_id : x.position_id) === v);
    setManager(m?.new_manager_id || ''); setDept(m?.new_department_id || ''); setSeat(m?.new_position_id || '');
    setReportsTo(m?.new_reports_to_id || ''); setAmount(String((kind === 'person' ? m?.new_pay_amount : m?.new_budget_amount) ?? ''));
  };
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    const p_data = kind === 'person'
      ? { employee_id: subject, new_manager_id: manager, new_department_id: dept, new_position_id: seat, new_pay_amount: amount }
      : { position_id: subject, new_reports_to_id: reportsTo, new_department_id: dept, new_budget_amount: amount };
    try { await rpc('hr', 'reorg_move_save', { p_scenario: data.scenario.id, p_data }); toast.success('Move saved'); onSaved(); }
    catch (err: any) { toast.error('That did not go through', { detail: err.message }); }
  }); };
  const deptSelect = (
    <label>New department<select value={dept} onChange={(e) => setDept(e.target.value)}>
      <option value="">No change</option>{data.departments.map((d) => <option key={d.id} value={d.id}>{d.name}</option>)}</select></label>
  );
  return (
    <Modal title={kind === 'person' ? 'Move a person' : 'Move a seat'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        {kind === 'person' ? (
          <>
            <label>Person<select value={subject} onChange={(e) => pick(e.target.value)} required>
              <option value="">Choose…</option>{data.people.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
            <label>New manager<select value={manager} onChange={(e) => setManager(e.target.value)}>
              <option value="">No change</option>{data.people.filter((p) => p.id !== subject).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
            {deptSelect}
            <label>New position<select value={seat} onChange={(e) => setSeat(e.target.value)}>
              <option value="">No change</option>{openSeats.map((t) => <option key={t.id} value={t.id}>#{t.position_number} {t.title || ''}</option>)}</select></label>
            <label>New pay (same pay type as today)<input type="number" min={0} step="0.01" value={amount} onChange={(e) => setAmount(e.target.value)} placeholder="No change" /></label>
          </>
        ) : (
          <>
            <label>Seat<select value={subject} onChange={(e) => pick(e.target.value)} required>
              <option value="">Choose…</option>{data.seats.map((t) => <option key={t.id} value={t.id}>#{t.position_number} {t.title || ''}</option>)}</select></label>
            <label>Reports to seat<select value={reportsTo} onChange={(e) => setReportsTo(e.target.value)}>
              <option value="">No change</option>{data.seats.filter((t) => t.id !== subject).map((t) => <option key={t.id} value={t.id}>#{t.position_number} {t.title || ''}</option>)}</select></label>
            {deptSelect}
            <label>New budget per year<input type="number" min={0} step="1" value={amount} onChange={(e) => setAmount(e.target.value)} placeholder="No change" /></label>
          </>
        )}
        <p className="muted small">Leave everything as “No change” to remove this {kind === 'person' ? 'person’s' : 'seat’s'} move.</p>
        <div className="row"><button className="primary" disabled={busy || !subject}>Save move</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
