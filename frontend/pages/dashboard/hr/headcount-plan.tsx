import Link from 'next/link';
import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Pill, Stat, day, money, num } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

// Headcount plan: planned people and cost per department per quarter, next to what really happened
// (people on the books, hires, leavers, pay) and today's filled and open seats from Positions.
// Server side: hr.hc_plan_* in migration 7031. Only HR sees it; actual cost only for payroll.
export default function HeadcountPlan() {
  return <AppShell><HeadcountPlanApp /></AppShell>;
}

type Quarter = {
  quarter: number; planned_headcount: number | null; planned_cost: number | null; note: string;
  people: number | null; hires: number | null; leavers: number | null; actual_cost: number | null; has_actuals: boolean;
};
type Dept = { department_id: string | null; department: string | null; filled: number; open: number; quarters: Quarter[] };
type Data = { year: number; current_quarter: number | null; can_see_pay: boolean; departments: Dept[] };
type Seat = {
  id: string; number: number; title: string; location: string; fte: number; budget_amount: number | null; created_at: string;
  open_req_number: number | null; open_req_status: string | null;
};
type Editing = { dept: Dept; q: Quarter };

const TITLE = 'Headcount plan';
const LINE = 'Plan people and cost by department for each quarter, and see how the real numbers compare.';
const QUARTERS = [1, 2, 3, 4];
const deptName = (d: Dept) => d.department || 'No department';

function Page({ actions, children }: { actions?: ReactNode; children: ReactNode }) {
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div><h1>{TITLE}</h1><p className="muted">{LINE}</p></div>
        {actions && <div className={g.actions}>{actions}</div>}
      </div>
      {children}
    </div>
  );
}

// Over plan by more than 10% (or any amount when the plan is 0) is bad, under plan is a warning.
function variance(actual: number | null, plan: number | null): { diff: number; tone: 'good' | 'warn' | 'bad' } | null {
  if (actual === null || plan === null) return null;
  const diff = Number(actual) - Number(plan);
  if (diff === 0) return { diff, tone: 'good' };
  if (diff > 0) return { diff, tone: Number(plan) === 0 || diff / Number(plan) > 0.1 ? 'bad' : 'warn' };
  return { diff, tone: 'warn' };
}
const signed = (n: number, fmt: (v: number) => string) => (n > 0 ? `+${fmt(n)}` : n < 0 ? `-${fmt(-n)}` : fmt(0));

function HeadcountPlanApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [year, setYear] = useState(new Date().getFullYear());
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Editing | null>(null);
  const [seatsFor, setSeatsFor] = useState<Dept | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('hr', 'hc_plan_overview', { p_year: year })); setError(''); } catch (err: any) { setError(err.message); }
  }, [year]);
  useEffect(() => { setData(null); load(); }, [load]);

  const yearPicker = (
    <select aria-label="Year" value={year} onChange={(e) => setYear(Number(e.target.value))}>
      {[-2, -1, 0, 1, 2].map((o) => { const y = new Date().getFullYear() + o; return <option key={y} value={y}>{y}</option>; })}
    </select>
  );

  if (!data) {
    return <Page actions={yearPicker}>{error ? <ErrorNotice message={error} onRetry={load} /> : <><SkeletonStats count={4} /><SkeletonTable rows={6} /></>}</Page>;
  }

  const copyForward = (q: number) => run(async () => {
    try {
      const n = await rpc<number>('hr', 'hc_plan_copy_forward', { p_year: year, p_quarter: q });
      toast.success(n ? `Copied Q${q} into the later quarters` : `Q${q} has no plan to copy`); load();
    } catch (err: any) { toast.error('That did not go through', { detail: err.message }); }
  });

  // Stats use the current quarter of this year, else the last quarter with actuals, else Q1.
  const focusQ = data.current_quarter ?? (data.departments[0]?.quarters.filter((q) => q.has_actuals).pop()?.quarter || 1);
  const sum = (pick: (q: Quarter) => number | null) => {
    const vals = data.departments.map((d) => pick(d.quarters[focusQ - 1])).filter((v): v is number => v !== null);
    return vals.length ? vals.reduce((a, b) => a + Number(b), 0) : null;
  };
  const planHc = sum((q) => q.planned_headcount);
  const actualHc = sum((q) => q.people);
  const planCost = sum((q) => q.planned_cost);
  const actualCost = data.can_see_pay ? sum((q) => q.actual_cost) : null;
  const openSeats = data.departments.reduce((a, d) => a + d.open, 0);
  const filled = data.departments.reduce((a, d) => a + d.filled, 0);
  const hcVar = variance(actualHc, planHc);
  const hasPlan = data.departments.some((d) => d.quarters.some((q) => q.planned_headcount !== null || q.planned_cost !== null));

  return (
    <Page actions={yearPicker}>
      <div className="stats">
        <Stat label={`Planned people, Q${focusQ}`} value={planHc !== null ? num(planHc, 1) : '-'} />
        <Stat label={`People now, Q${focusQ}`} value={actualHc !== null ? actualHc : '-'} tone={hcVar?.tone}
          note={hcVar ? `${signed(hcVar.diff, (v) => num(v, 1))} against plan` : undefined} />
        <Stat label={`Planned cost, Q${focusQ}`} value={planCost !== null ? money(planCost) : '-'}
          note={actualCost !== null ? `Pay of people now: ${money(actualCost)}` : undefined} />
        <Stat label="Seats today" value={`${filled} filled`} tone={openSeats ? 'warn' : undefined} note={`${openSeats} open`} href="/dashboard/hr/positions" />
      </div>

      {data.departments.length === 0 ? (
        <EmptyState icon="team" title="Add departments first" line="The plan is set per department. Add departments in HR, then come back to plan each quarter." />
      ) : (
        <div className={g.section}>
          {!hasPlan && <p className="muted">No plan yet for {year}. Click a quarter in any row to set planned people and cost.</p>}
          <table>
            <thead>
              <tr>
                <th>Department</th>
                {QUARTERS.map((q) => (
                  <th key={q} className="num">
                    Q{q}{data.current_quarter === q ? ' (now)' : ''}
                    {canEdit && q < 4 && <div><button className="link small" disabled={busy} onClick={() => copyForward(q)} title={`Copy Q${q} plan into later quarters`}>Copy on</button></div>}
                  </th>
                ))}
                <th className="num">Seats today</th>
              </tr>
            </thead>
            <tbody>
              {data.departments.map((d) => (
                <tr key={d.department_id || 'none'}>
                  <td className="wrap"><strong>{deptName(d)}</strong></td>
                  {d.quarters.map((q) => <QuarterCell key={q.quarter} q={q} canSeePay={data.can_see_pay} onClick={canEdit ? () => setEditing({ dept: d, q }) : undefined} />)}
                  <td className="num">
                    <div>{d.filled} filled</div>
                    {d.open > 0 ? <button className="link small" onClick={() => setSeatsFor(d)}>{d.open} open</button> : <span className="muted small">0 open</span>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
          <p className="muted small">
            Each quarter shows people on the books at its end (today for the current quarter) against the plan, plus hires and leavers in it.
            Over plan by more than 10% shows red, under plan shows amber. Seats come from Positions and show today only.
          </p>
        </div>
      )}

      {editing && <EditModal year={year} editing={editing} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
      {seatsFor && <SeatsModal dept={seatsFor} onClose={() => setSeatsFor(null)} />}
    </Page>
  );
}

function QuarterCell({ q, canSeePay, onClick }: { q: Quarter; canSeePay: boolean; onClick?: () => void }) {
  const v = variance(q.people, q.planned_headcount);
  const costV = canSeePay ? variance(q.actual_cost, q.planned_cost) : null;
  const body = (
    <>
      <div>
        {q.has_actuals ? <strong>{q.people}</strong> : <span className="muted">-</span>}
        <span className="muted"> / {q.planned_headcount !== null ? num(q.planned_headcount, 1) : 'no plan'}</span>
      </div>
      {v && v.diff !== 0 && <Pill tone={v.tone}>{signed(v.diff, (x) => num(x, 1))}</Pill>}
      {q.has_actuals && (q.hires || q.leavers) ? <div className="muted small">+{q.hires} in, -{q.leavers} out</div> : null}
      {q.planned_cost !== null && <div className="muted small">Plan {money(q.planned_cost)}</div>}
      {costV && costV.diff !== 0 && <div className="small"><Pill tone={costV.tone}>Pay {signed(costV.diff, (x) => money(x))}</Pill></div>}
      {q.note && <div className="muted small" title={q.note}>Note</div>}
    </>
  );
  return (
    <td className="num">
      {onClick ? <button className="link" style={{ textAlign: 'right', width: '100%' }} onClick={onClick} title="Change the plan">{body}</button> : body}
    </td>
  );
}

function EditModal({ year, editing, onClose, onSaved }: { year: number; editing: Editing; onClose: () => void; onSaved: () => void }) {
  const { dept, q } = editing;
  const [hc, setHc] = useState(q.planned_headcount !== null ? String(q.planned_headcount) : '');
  const [cost, setCost] = useState(q.planned_cost !== null ? String(q.planned_cost) : '');
  const [note, setNote] = useState(q.note);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('hr', 'hc_plan_save', { p_year: year, p_quarter: q.quarter, p_department: dept.department_id,
          p_data: { planned_headcount: hc, planned_cost: cost, note } });
        toast.success(hc === '' && cost === '' && note.trim() === '' ? 'Plan cleared' : 'Plan saved');
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={`${deptName(dept)}, Q${q.quarter} ${year}`} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Planned people<input type="number" min={0} step={0.5} value={hc} onChange={(e) => setHc(e.target.value)} placeholder="Headcount at the end of the quarter" /></label>
          <label>Planned cost for the quarter<input type="number" min={0} step={1} value={cost} onChange={(e) => setCost(e.target.value)} placeholder="Pay and costs for these 3 months" /></label>
        </div>
        <label>Note<textarea maxLength={500} rows={2} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Why the number changes, which hires are planned" /></label>
        {q.has_actuals && <p className="muted small" style={{ margin: 0 }}>Actual: {q.people} people, {q.hires} hired, {q.leavers} left.</p>}
        <p className="muted small" style={{ margin: 0 }}>Leave everything empty to remove this quarter from the plan.</p>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

function SeatsModal({ dept, onClose }: { dept: Dept; onClose: () => void }) {
  const [seats, setSeats] = useState<Seat[] | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    try { setSeats(await rpc<Seat[]>('hr', 'hc_plan_open_seats', { p_department: dept.department_id })); setError(''); } catch (err: any) { setError(err.message); }
  }, [dept.department_id]);
  useEffect(() => { load(); }, [load]);

  return (
    <Modal title={`Open seats in ${deptName(dept)}`} onClose={onClose} wide>
      {error ? <ErrorNotice message={error} onRetry={load} /> : !seats ? <SkeletonTable rows={3} /> : seats.length === 0 ? (
        <EmptyState compact icon="users" title="No open seats" line="Every open seat in this department has someone in it." />
      ) : (
        <table>
          <thead><tr><th>Position</th><th>Location</th><th className="num">FTE</th><th className="num">Yearly budget</th><th>Since</th><th>Hiring</th></tr></thead>
          <tbody>
            {seats.map((s) => (
              <tr key={s.id}>
                <td className="wrap"><Link href={`/dashboard/hr/positions?id=${s.id}`}><strong>{s.title}</strong></Link><div className="muted small">P-{s.number}</div></td>
                <td>{s.location || '-'}</td>
                <td className="num">{num(s.fte, 2)}</td>
                <td className="num">{s.budget_amount !== null ? money(s.budget_amount) : '-'}</td>
                <td>{day(s.created_at)}</td>
                <td>{s.open_req_number ? <Pill tone={s.open_req_status === 'approved' ? 'good' : 'info'}>Request {s.open_req_number}, {s.open_req_status}</Pill> : <span className="muted small">No request yet</span>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </Modal>
  );
}
