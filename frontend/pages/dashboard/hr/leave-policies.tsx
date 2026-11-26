import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Leave policies. How each type of leave is earned (all at the start of the leave year, or monthly), more days after
// years of service, when the leave year starts, manual adjustments to a balance, and time in lieu from approved
// overtime. Companies that change nothing here keep their balances exactly as before.
export default function LeavePolicies() {
  return <AppShell><LeavePoliciesApp /></AppShell>;
}

type Tab = 'balances' | 'adjustments' | 'policies';

const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

const days = (v: any) => {
  if (v === null || v === undefined || v === '') return '';
  const n = Number(v);
  const text = Number.isInteger(n) ? String(n) : n.toFixed(2).replace(/0$/, '');
  return `${text} ${Math.abs(n) === 1 ? 'day' : 'days'}`;
};
const signed = (v: any) => (Number(v) > 0 ? `+${days(v)}` : days(v));

function LeavePoliciesApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [year, setYear] = useState<number | null>(null);
  const [tab, setTab] = useState<Tab>('balances');
  const [typeId, setTypeId] = useState('');
  const [q, setQ] = useState('');
  const [adjusting, setAdjusting] = useState<any>(null);
  const [toil, setToil] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = async (y = year) => {
    try {
      const result = await rpc('hr', 'leave_policy_overview', y ? { p_year: y } : {});
      setData(result);
      setYear(result.leave_year.year);
      setTypeId((current) => {
        const types: any[] = result.types || [];
        if (current && types.some((t) => t.id === current)) return current;
        return (types.find((t) => t.is_active && (Number(t.days_per_year) > 0 || t.time_in_lieu)) || types[0])?.id || '';
      });
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const act = (work: () => Promise<any>, done: string | ((result: any) => string), detail?: (result: any) => string | undefined) => run(async () => {
    try {
      const result = await work();
      const extra = detail?.(result);
      toast.success(typeof done === 'function' ? done(result) : done, extra ? { detail: extra } : undefined);
      await load();
      return true;
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
      return false;
    }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Leave policies</h1>
        <p className="muted">How leave is earned, extra days for long service, when the leave year starts, adjustments and time in lieu.</p>
      </div>
      {data?.can_manage && (
        <div className="row-actions">
          <button className="primary always" onClick={() => setAdjusting(blankAdjust(data, typeId))}><Icon name="plus" size={15} /> Adjust a balance</button>
        </div>
      )}
    </div>
  );

  if (!data) return <div className="stack"><HrNav />{head}{error ? <ErrorNotice title="Leave policies didn’t load" message={error} onRetry={() => load()} /> : <><SkeletonStats count={4} /><SkeletonTable rows={5} columns={6} /></>}</div>;

  const ly = data.leave_year;
  const types: any[] = data.types || [];
  const people: any[] = data.people || [];
  const adjustments: any[] = data.adjustments || [];
  const overtime: any[] = data.overtime || [];
  const toilTypes = types.filter((t) => t.time_in_lieu && t.is_active);
  const tabs: [Tab, string][] = [
    ['balances', 'Balances'],
    ['adjustments', `Adjustments and time in lieu${overtime.length && toilTypes.length ? ` (${overtime.length})` : ''}`],
    ...(data.can_manage ? [['policies', 'Policies'] as [Tab, string]] : []),
  ];
  const changeYear = (y: number) => { setYear(y); load(y); };
  const totalAdjusted = adjustments.reduce((t, a) => t + Number(a.days), 0);

  return (
    <div className="stack">
      <HrNav />
      {head}
      {error && <ErrorNotice message={error} onRetry={() => load()} />}

      <div className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'wrap', gap: 8 }}>
        <button className="small" aria-label="Previous leave year" disabled={busy} onClick={() => changeYear(ly.year - 1)}><Icon name="chevron-left" size={14} /></button>
        <strong>Leave year {ly.label}</strong>
        <button className="small" aria-label="Next leave year" disabled={busy} onClick={() => changeYear(ly.year + 1)}><Icon name="chevron-right" size={14} /></button>
        <span className="muted small">{formatDate(ly.start)} to {formatDate(ly.end)}</span>
        {ly.year !== ly.current && <button className="small ghost" onClick={() => changeYear(ly.current)}>Back to this year</button>}
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">Leave year starts</div><div className="stat-value">{ly.start_day} {MONTHS[ly.start_month - 1]}</div><div className="muted">{ly.start_month === 1 && ly.start_day === 1 ? 'The calendar year' : 'A custom leave year'}</div></div>
        <div className="card"><div className="stat-label">People</div><div className="stat-value">{people.length}</div><div className="muted">{data.role === 'hr' ? 'Employed in this leave year' : data.role === 'lead' ? 'You and your team' : 'Your own balance'}</div></div>
        <div className="card"><div className="stat-label">Adjustments</div><div className="stat-value">{adjustments.length}</div><div className="muted">{adjustments.length ? `${signed(totalAdjusted.toFixed(2))} in total this year` : 'None this leave year'}</div></div>
        <div className="card"><div className="stat-label">Overtime to take as time off</div><div className="stat-value">{overtime.length}</div><div className="muted">{toilTypes.length ? 'Approved and not yet paid' : data.can_manage ? 'Add a time in lieu type in Policies' : 'No time in lieu type yet'}</div></div>
      </div>

      <div className="tabs" role="tablist">
        {tabs.map(([key, label]) => (
          <button key={key} role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
        ))}
      </div>

      {tab === 'balances' && (
        <Balances people={people} types={types} typeId={typeId} setTypeId={setTypeId} q={q} setQ={setQ} canManage={data.can_manage}
          onAdjust={(person) => setAdjusting({ ...blankAdjust(data, typeId), employee_id: person.id })} />
      )}

      {tab === 'adjustments' && (
        <div className="stack">
          {data.can_toil && (
            <OvertimeList rows={overtime} toilTypes={toilTypes} canManage={data.can_manage} busy={busy} onTake={(row) => setToil({ row, type_id: toilTypes[0]?.id || '', note: '' })}
              onSetUp={() => setTab('policies')} />
          )}
          <AdjustmentList rows={adjustments} label={ly.label} busy={busy} canManage={data.can_manage}
            onAdd={() => setAdjusting(blankAdjust(data, typeId))}
            onDelete={async (row) => {
              const what = row.kind === 'time_in_lieu' ? `this time in lieu for ${row.employee}${row.overtime_request_id ? '? The overtime goes back to the payroll queue and will be paid' : ''}` : `this adjustment for ${row.employee}`;
              if (!(await confirmDialog(`Remove ${what}?`))) return;
              act(() => rpc('hr', 'leave_adjustment_delete', { p_id: row.id }), row.kind === 'time_in_lieu' ? 'Time in lieu removed' : 'Adjustment removed',
                (res) => `${res.back_to_payroll ? 'The overtime will be paid in the next pay run. ' : ''}${res.left !== null && res.left !== undefined ? `${days(res.left)} left.` : ''}`);
            }} />
        </div>
      )}

      {tab === 'policies' && data.can_manage && (
        <Policies data={data} busy={busy}
          onSaveYear={async (month, day) => {
            if (!(await confirmDialog('Changing when the leave year starts changes every balance for every person, and the years requests count in. Change it?'))) return;
            act(() => rpc('hr', 'leave_policy_save_year', { p_month: month, p_day: day }), 'Leave year saved', (res) => `This leave year is ${res.label}, ${formatDate(res.start)} to ${formatDate(res.end)}.`);
          }}
          onSaveType={(id, body) => act(() => rpc('hr', 'leave_policy_save_type', { p_type: id, p_data: body }), id ? 'Policy saved' : 'Leave type added')} />
      )}

      {adjusting && (
        <AdjustDrawer start={adjusting} people={people} types={types} label={ly.label} busy={busy} onClose={() => setAdjusting(null)}
          onSave={async (form) => {
            const ok = await act(() => rpc('hr', 'leave_adjust', { p_data: { ...form, leave_year: ly.year } }),
              (res) => `${signed(res.days)} recorded`,
              (res) => (res.balance?.left !== null && res.balance?.left !== undefined ? `${days(res.balance.left)} left now.` : undefined));
            if (ok) setAdjusting(null);
          }} />
      )}

      {toil && (
        <ToilDrawer job={toil} toilTypes={toilTypes} busy={busy} onClose={() => setToil(null)}
          onSave={async (typeIdPicked, note) => {
            const ok = await act(() => rpc('hr', 'leave_toil_from_overtime', { p_overtime: toil.row.id, p_type: typeIdPicked || null, p_note: note || null }),
              (res) => `${days(res.days)} of time in lieu added`, () => `${toil.row.employee}. This overtime will not be paid.`);
            if (ok) setToil(null);
          }} />
      )}
    </div>
  );
}

const blankAdjust = (data: any, typeId: string) => ({
  employee_id: data.people?.length === 1 ? data.people[0].id : '', leave_type_id: typeId || data.types?.[0]?.id || '', direction: 'add', days: '', reason: '',
});

function Balances({ people, types, typeId, setTypeId, q, setQ, canManage, onAdjust }: {
  people: any[]; types: any[]; typeId: string; setTypeId: (v: string) => void; q: string; setQ: (v: string) => void;
  canManage: boolean; onAdjust: (person: any) => void;
}) {
  const type = types.find((t) => t.id === typeId);
  const needle = q.trim().toLowerCase();
  const rows = people.filter((p) => !needle || `${p.name} ${p.job_title || ''}`.toLowerCase().includes(needle))
    .map((p) => ({ person: p, b: (p.balances || []).find((x: any) => x.leave_type_id === typeId) }));
  if (!types.length) return <div className="card"><EmptyState compact icon="leave" title="No leave types yet" line="Add leave types in HR settings first." /></div>;
  const monthly = type?.accrual === 'monthly';
  return (
    <div className="card table-wrap">
      <div className="row-actions" style={{ justifyContent: 'space-between', flexWrap: 'wrap', marginBottom: 8, gap: 8 }}>
        <select aria-label="Type of leave" value={typeId} onChange={(e) => setTypeId(e.target.value)} style={{ width: 'auto' }}>
          {types.map((t) => <option key={t.id} value={t.id}>{t.name}{t.is_active ? '' : ' (off)'}</option>)}
        </select>
        {people.length > 1 && <input type="search" aria-label="Search people" placeholder="Search people" value={q} onChange={(e) => setQ(e.target.value)} style={{ maxWidth: 280 }} />}
      </div>
      {type && <p className="muted small" style={{ marginTop: 0 }}><PolicyLine type={type} /></p>}
      {rows.length === 0 ? <EmptyState compact icon="team" title="No one to show" line={people.length ? 'No one matches that search.' : 'No one is employed in this leave year.'} /> : (
        <table>
          <thead><tr>
            <th>Person</th><th className="num">A year</th><th className="num">{monthly ? 'Earned so far' : 'Allowance'}</th><th className="num">Carried over</th>
            <th className="num">Added</th><th className="num">Taken</th><th className="num">Waiting</th><th className="num">Left now</th><th className="num">Left at year end</th>{canManage && <th />}
          </tr></thead>
          <tbody>
            {rows.map(({ person, b }) => (
              <tr key={person.id}>
                <td className="wrap"><b>{person.name}</b>{person.is_mine && <span className="muted small"> (me)</span>}{person.job_title && <div className="muted small">{person.job_title}</div>}</td>
                {!b ? <td colSpan={8} className="muted">Not used</td> : !b.limited ? (
                  <>
                    <td className="num muted">No limit</td><td className="num" /><td className="num" /><td className="num" />
                    <td className="num">{days(b.taken)}</td><td className="num">{Number(b.pending) ? days(b.pending) : ''}</td><td className="num" /><td className="num" />
                  </>
                ) : (
                  <>
                    <td className="num">{days(b.entitlement_days)}{b.service_years > 0 && <div className="muted small">{b.service_years} {b.service_years === 1 ? 'year' : 'years'} of service</div>}</td>
                    <td className="num">{monthly ? <>{days(b.accrued)}<div className="muted small">of {days(b.allowance)}</div></> : days(b.allowance)}</td>
                    <td className="num">{Number(b.carried_over) ? days(b.carried_over) : ''}</td>
                    <td className="num">{Number(b.adjusted) + Number(b.time_in_lieu) ? signed((Number(b.adjusted) + Number(b.time_in_lieu)).toFixed(2)) : ''}</td>
                    <td className="num">{days(b.taken)}</td>
                    <td className="num">{Number(b.pending) ? days(b.pending) : ''}</td>
                    <td className="num" style={Number(b.left) < 0 ? { color: 'var(--danger)' } : undefined}><b>{days(b.left)}</b></td>
                    <td className="num">{days(b.left_by_year_end)}</td>
                  </>
                )}
                {canManage && <td className="row-actions"><button className="small" onClick={() => onAdjust(person)}>Adjust</button></td>}
              </tr>
            ))}
          </tbody>
        </table>
      )}
      <p className="muted small">Waiting requests count against the balance until they are decided. {monthly ? 'Left now uses what has been earned so far, unless booking ahead is allowed.' : ''}</p>
    </div>
  );
}

function PolicyLine({ type }: { type: any }) {
  const steps: any[] = type.service_steps || [];
  const parts: string[] = [];
  if (type.time_in_lieu) parts.push(`Time in lieu: earned from overtime${type.toil_at_overtime_rate ? ' at the overtime rate' : ', hour for hour'}`);
  if (Number(type.days_per_year) > 0) {
    parts.push(type.accrual === 'monthly'
      ? `${days(type.days_per_year)} a year, earned monthly (${days((Number(type.days_per_year) / 12).toFixed(2))} a month)${type.book_ahead ? ', can be booked ahead' : ', only what is earned by the leave date can be booked'}`
      : `${days(type.days_per_year)} a year from the start of the leave year`);
  } else if (!type.time_in_lieu) parts.push('No yearly limit');
  if (steps.length) parts.push(steps.map((s) => `${days(s.days)} after ${s.after_years} ${s.after_years === 1 ? 'year' : 'years'}`).join(', '));
  if (Number(type.max_carry_over) > 0) parts.push(`up to ${days(type.max_carry_over)} carried over`);
  return <>{parts.join('. ')}.</>;
}

function OvertimeList({ rows, toilTypes, canManage, busy, onTake, onSetUp }: {
  rows: any[]; toilTypes: any[]; canManage: boolean; busy: boolean; onTake: (row: any) => void; onSetUp: () => void;
}) {
  return (
    <div className="card table-wrap">
      <h2 style={{ marginTop: 0 }}>Approved overtime</h2>
      <p className="muted small" style={{ marginTop: 0 }}>Approved overtime that has not been paid yet. Take it as time off instead and it is not paid in the next pay run.</p>
      {!toilTypes.length ? (
        <EmptyState compact icon="clock" title="No time in lieu type yet" line="Add a leave type for time in lieu, then overtime can be taken as time off."
          action={canManage ? { label: 'Set one up', onClick: onSetUp } : undefined} />
      ) : rows.length === 0 ? (
        <EmptyState compact tone="done" icon="clock" title="Nothing waiting" line="Approved, unpaid overtime from the last 180 days shows here." />
      ) : (
        <table>
          <thead><tr><th>Person</th><th>Date</th><th className="num">Hours</th><th className="num">As time off</th><th>Reason</th><th /></tr></thead>
          <tbody>
            {rows.map((r) => {
              const atRate = toilTypes[0]?.toil_at_overtime_rate;
              return (
                <tr key={r.id}>
                  <td className="wrap"><b>{r.employee}</b></td>
                  <td>{formatDate(r.work_date)}</td>
                  <td className="num">{Number(r.hours)} h<div className="muted small">at {Number(r.multiplier)}×</div></td>
                  <td className="num">{days(atRate ? r.days_at_rate : r.days_hour_for_hour)}<div className="muted small">{Number(r.hours_per_day)} h a day</div></td>
                  <td className="wrap small">{r.reason}</td>
                  <td className="row-actions"><button className="small primary" disabled={busy} onClick={() => onTake(r)}>Take as time off</button></td>
                </tr>
              );
            })}
          </tbody>
        </table>
      )}
    </div>
  );
}

function AdjustmentList({ rows, label, busy, canManage, onAdd, onDelete }: {
  rows: any[]; label: string; busy: boolean; canManage: boolean; onAdd: () => void; onDelete: (row: any) => void;
}) {
  return (
    <div className="card table-wrap">
      <div className="row-actions" style={{ justifyContent: 'space-between', flexWrap: 'wrap', marginBottom: 8 }}>
        <h2 style={{ margin: 0 }}>Adjustments in {label}</h2>
        {canManage && <button className="small" onClick={onAdd}><Icon name="plus" size={14} /> Add</button>}
      </div>
      {rows.length === 0 ? (
        <EmptyState compact icon="leave" title="No adjustments" line="Days added to or taken off a balance, and time in lieu, show here."
          action={canManage ? { label: 'Adjust a balance', onClick: onAdd } : undefined} />
      ) : (
        <table>
          <thead><tr><th>Person</th><th>Type</th><th className="num">Days</th><th>Reason</th><th>By</th><th /></tr></thead>
          <tbody>
            {rows.map((r) => (
              <tr key={r.id}>
                <td className="wrap"><b>{r.employee}</b></td>
                <td className="wrap">{r.leave_type}<div className="muted small">{r.kind === 'time_in_lieu' ? 'Time in lieu' : 'Adjustment'}</div></td>
                <td className="num" style={{ color: Number(r.days) < 0 ? 'var(--danger)' : undefined }}>{signed(r.days)}</td>
                <td className="wrap small">{r.reason}{r.overtime_date && <div className="muted">From overtime on {formatDate(r.overtime_date)}</div>}</td>
                <td className="wrap small">{r.created_by || 'Someone'}<div className="muted">{formatDate(r.created_at)}</div></td>
                <td className="row-actions">{r.can_delete && <button className="small ghost" disabled={busy} onClick={() => onDelete(r)}>Remove</button>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </div>
  );
}

function AdjustDrawer({ start, people, types, label, busy, onClose, onSave }: {
  start: any; people: any[]; types: any[]; label: string; busy: boolean; onClose: () => void; onSave: (form: any) => void;
}) {
  const [form, setForm] = useState<any>(start);
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const person = people.find((p) => p.id === form.employee_id);
  const balance = person?.balances?.find((b: any) => b.leave_type_id === form.leave_type_id);
  const amount = Number(form.days) || 0;
  const submit = (event: FormEvent) => {
    event.preventDefault();
    onSave({ employee_id: form.employee_id, leave_type_id: form.leave_type_id, days: form.direction === 'remove' ? -amount : amount, reason: form.reason });
  };
  return (
    <Drawer open title="Adjust a balance" subtitle={`Leave year ${label}`} onClose={onClose}
      footer={<>
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" form="leave-adjust" disabled={busy || !amount}>Save adjustment</button>
      </>}>
      <form id="leave-adjust" className="form-grid" onSubmit={submit}>
        <label style={{ gridColumn: '1 / -1' }}>Person
          <select required value={form.employee_id} onChange={(e) => set({ employee_id: e.target.value })}>
            <option value="">Choose a person</option>
            {people.map((p) => <option key={p.id} value={p.id}>{p.name}{p.job_title ? `, ${p.job_title}` : ''}</option>)}
          </select>
        </label>
        <label style={{ gridColumn: '1 / -1' }}>Type of leave
          <select required value={form.leave_type_id} onChange={(e) => set({ leave_type_id: e.target.value })}>
            {types.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
          </select>
        </label>
        <label>Add or take off
          <select value={form.direction} onChange={(e) => set({ direction: e.target.value })}>
            <option value="add">Add days</option>
            <option value="remove">Take days off</option>
          </select>
        </label>
        <label>Days<input type="number" required min={0.25} max={366} step={0.25} inputMode="decimal" value={form.days} onChange={(e) => set({ days: e.target.value })} /></label>
        <label style={{ gridColumn: '1 / -1' }}>Reason<textarea required rows={3} maxLength={500} placeholder="Worked a bank holiday, correction after moving from another system, company closure day" value={form.reason} onChange={(e) => set({ reason: e.target.value })} /></label>
        {balance && balance.limited && (
          <p className="muted small" style={{ gridColumn: '1 / -1' }}>
            {days(balance.left)} left now.{amount > 0 && ` After this: ${days((Number(balance.left) + (form.direction === 'remove' ? -amount : amount)).toFixed(2))}.`}
          </p>
        )}
        <p className="muted small" style={{ gridColumn: '1 / -1' }}>The person sees the adjustment and the reason on their balance.</p>
      </form>
    </Drawer>
  );
}

function ToilDrawer({ job, toilTypes, busy, onClose, onSave }: {
  job: any; toilTypes: any[]; busy: boolean; onClose: () => void; onSave: (typeId: string, note: string) => void;
}) {
  const [typeId, setTypeId] = useState(job.type_id);
  const [note, setNote] = useState('');
  const r = job.row;
  const type = toilTypes.find((t) => t.id === typeId);
  const shown = type?.toil_at_overtime_rate ? r.days_at_rate : r.days_hour_for_hour;
  return (
    <Drawer open title="Take overtime as time off" subtitle={`${r.employee}, ${formatDate(r.work_date)}, ${Number(r.hours)} h`} onClose={onClose}
      footer={<>
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" form="leave-toil" disabled={busy || !typeId}>Add {days(shown)}</button>
      </>}>
      <form id="leave-toil" className="form-grid" onSubmit={(e: FormEvent) => { e.preventDefault(); onSave(typeId, note.trim()); }}>
        {toilTypes.length > 1 && (
          <label style={{ gridColumn: '1 / -1' }}>Type of leave
            <select value={typeId} onChange={(e) => setTypeId(e.target.value)}>
              {toilTypes.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
            </select>
          </label>
        )}
        <p className="small" style={{ gridColumn: '1 / -1', margin: 0 }}>
          {Number(r.hours)} h{type?.toil_at_overtime_rate ? ` at ${Number(r.multiplier)}×` : ''} ÷ {Number(r.hours_per_day)} h a day = <b>{days(shown)}</b>
        </p>
        <label style={{ gridColumn: '1 / -1' }}>Note (optional)<textarea rows={2} maxLength={500} placeholder="Agreed with the team lead" value={note} onChange={(e) => setNote(e.target.value)} /></label>
        <p className="muted small" style={{ gridColumn: '1 / -1' }}>The overtime is not paid while this time in lieu exists. Remove it here to send the overtime back to payroll.</p>
      </form>
    </Drawer>
  );
}

function Policies({ data, busy, onSaveYear, onSaveType }: {
  data: any; busy: boolean; onSaveYear: (month: number, day: number) => void; onSaveType: (id: string | null, body: any) => Promise<boolean>;
}) {
  const ly = data.leave_year;
  const [month, setMonth] = useState(String(ly.start_month));
  const [day, setDay] = useState(String(ly.start_day));
  const [adding, setAdding] = useState(false);
  const types: any[] = data.types || [];
  const hasToil = types.some((t) => t.time_in_lieu);
  return (
    <div className="stack">
      <form className="card form-grid" onSubmit={(e: FormEvent) => { e.preventDefault(); onSaveYear(Number(month), Number(day)); }}>
        <h2 style={{ gridColumn: '1 / -1', margin: 0 }}>Leave year</h2>
        <label>Starts on day<input type="number" required min={1} max={28} value={day} onChange={(e) => setDay(e.target.value)} /></label>
        <label>Of
          <select value={month} onChange={(e) => setMonth(e.target.value)}>
            {MONTHS.map((m, n) => <option key={m} value={n + 1}>{m}</option>)}
          </select>
        </label>
        <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>
          1 January is the calendar year. A leave year from 1 April runs to 31 March and is called 2026/27. Requests count in the leave year of their first day and cannot cross into the next one.
        </p>
        <div className="row-actions" style={{ gridColumn: '1 / -1' }}>
          <button className="primary" disabled={busy || (Number(month) === ly.start_month && Number(day) === ly.start_day)}>Save leave year</button>
        </div>
      </form>

      {types.filter((t) => t.is_active || t.adjustments > 0).map((t) => <TypePolicy key={t.id} type={t} busy={busy} onSave={(body) => onSaveType(t.id, body)} />)}

      <div className="card">
        {adding ? (
          <NewToilType busy={busy} onCancel={() => setAdding(false)} onSave={async (body) => { if (await onSaveType(null, body)) setAdding(false); }} />
        ) : (
          <div className="row-actions" style={{ justifyContent: 'space-between', flexWrap: 'wrap' }}>
            <span className="muted small">{hasToil ? 'Add another time in lieu type, for example one per site.' : 'Let people take approved overtime as time off instead of pay.'}</span>
            <button onClick={() => setAdding(true)}><Icon name="plus" size={14} /> Add a time in lieu type</button>
          </div>
        )}
      </div>
      <p className="muted small">Names, days a year and turning types on or off are in HR settings.</p>
    </div>
  );
}

function TypePolicy({ type, busy, onSave }: { type: any; busy: boolean; onSave: (body: any) => Promise<boolean> }) {
  const initial = () => ({
    accrual: type.accrual, book_ahead: !!type.book_ahead, time_in_lieu: !!type.time_in_lieu, toil_at_overtime_rate: !!type.toil_at_overtime_rate,
    max_carry_over: String(Number(type.max_carry_over)),
    steps: (type.service_steps || []).map((s: any) => ({ after_years: String(s.after_years), days: String(s.days) })),
  });
  const [form, setForm] = useState<any>(initial);
  useEffect(() => { setForm(initial()); }, [type]);
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const perYear = Number(type.days_per_year);
  const setStep = (n: number, patch: any) => set({ steps: form.steps.map((s: any, i: number) => (i === n ? { ...s, ...patch } : s)) });
  const submit = (event: FormEvent) => {
    event.preventDefault();
    const body: any = {
      accrual: form.accrual, book_ahead: form.book_ahead, time_in_lieu: form.time_in_lieu, toil_at_overtime_rate: form.toil_at_overtime_rate,
      service_steps: form.steps.filter((s: any) => s.after_years !== '' && s.days !== '').map((s: any) => ({ after_years: Number(s.after_years), days: Number(s.days) })),
    };
    if (form.time_in_lieu) body.max_carry_over = Number(form.max_carry_over) || 0;
    onSave(body);
  };
  return (
    <form className="card form-grid" onSubmit={submit}>
      <div style={{ gridColumn: '1 / -1' }}>
        <h2 style={{ margin: 0 }}>{type.name}{!type.is_active && <span className="badge inactive" style={{ marginLeft: 8 }}>Off</span>}</h2>
        <p className="muted small" style={{ margin: '4px 0 0' }}><PolicyLine type={type} /></p>
      </div>
      {perYear > 0 && (
        <>
          <label>How it is earned
            <select value={form.accrual} onChange={(e) => set({ accrual: e.target.value })}>
              <option value="upfront">All at the start of the leave year</option>
              <option value="monthly">Monthly</option>
            </select>
            {form.accrual === 'monthly' && <span className="muted small">{days((perYear / 12).toFixed(2))} on the first day of each month. Joiners and leavers earn the share of the month they work.</span>}
          </label>
          {form.accrual === 'monthly' && (
            <label style={{ flexDirection: 'row', alignItems: 'center', gap: 8, alignSelf: 'end' }}>
              <input type="checkbox" checked={form.book_ahead} onChange={(e) => set({ book_ahead: e.target.checked })} />
              Can book days not earned yet
            </label>
          )}
          <fieldset style={{ gridColumn: '1 / -1', border: 0, padding: 0, margin: 0 }}>
            <legend className="small">More days for long service</legend>
            {form.steps.length === 0 && <p className="muted small" style={{ margin: '4px 0' }}>Everyone gets {days(perYear)} a year.</p>}
            {form.steps.map((s: any, n: number) => (
              <div key={n} className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'wrap', gap: 8, marginTop: 6 }}>
                <label style={{ flexDirection: 'row', alignItems: 'center', gap: 6 }}>After
                  <input type="number" aria-label="Years of service" min={1} max={60} required value={s.after_years} onChange={(e) => setStep(n, { after_years: e.target.value })} style={{ width: 80 }} /> years
                </label>
                <label style={{ flexDirection: 'row', alignItems: 'center', gap: 6 }}>
                  <input type="number" aria-label="Days a year" min={0} max={366} step={0.5} required value={s.days} onChange={(e) => setStep(n, { days: e.target.value })} style={{ width: 90 }} /> days a year
                </label>
                <button type="button" className="small ghost" onClick={() => set({ steps: form.steps.filter((_: any, i: number) => i !== n) })} aria-label="Remove step">Remove</button>
              </div>
            ))}
            {form.steps.length < 10 && (
              <button type="button" className="small" style={{ marginTop: 8 }}
                onClick={() => set({ steps: [...form.steps, { after_years: String((Number(form.steps[form.steps.length - 1]?.after_years) || 0) + 5), days: String(perYear + 2 * (form.steps.length + 1)) }] })}>
                <Icon name="plus" size={14} /> Add a step
              </button>
            )}
            <p className="muted small" style={{ margin: '6px 0 0' }}>Counted in completed years of service on the first day of the leave year.</p>
          </fieldset>
        </>
      )}
      {(type.time_in_lieu || perYear === 0) && (
        <>
          <label style={{ flexDirection: 'row', alignItems: 'center', gap: 8 }}>
            <input type="checkbox" checked={form.time_in_lieu} onChange={(e) => set({ time_in_lieu: e.target.checked })} />
            Time in lieu (earned from overtime)
          </label>
          {form.time_in_lieu && (
            <>
              <label style={{ flexDirection: 'row', alignItems: 'center', gap: 8 }}>
                <input type="checkbox" checked={form.toil_at_overtime_rate} onChange={(e) => set({ toil_at_overtime_rate: e.target.checked })} />
                Count overtime at its rate (1.5× gives 1.5 hours off)
              </label>
              <label>Carry over to next year (days)<input type="number" min={0} max={366} step={0.5} value={form.max_carry_over} onChange={(e) => set({ max_carry_over: e.target.value })} /></label>
            </>
          )}
        </>
      )}
      <div className="row-actions" style={{ gridColumn: '1 / -1' }}>
        <button className="primary" disabled={busy}>Save policy</button>
      </div>
    </form>
  );
}

function NewToilType({ busy, onCancel, onSave }: { busy: boolean; onCancel: () => void; onSave: (body: any) => void }) {
  const [name, setName] = useState('Time in lieu');
  const [atRate, setAtRate] = useState(false);
  const [carry, setCarry] = useState('0');
  return (
    <form className="form-grid" onSubmit={(e: FormEvent) => { e.preventDefault(); onSave({ name: name.trim(), days_per_year: 0, paid: true, time_in_lieu: true, toil_at_overtime_rate: atRate, max_carry_over: Number(carry) || 0 }); }}>
      <h2 style={{ gridColumn: '1 / -1', margin: 0 }}>New time in lieu type</h2>
      <label>Name<input required maxLength={60} value={name} onChange={(e) => setName(e.target.value)} /></label>
      <label>Carry over to next year (days)<input type="number" min={0} max={366} step={0.5} value={carry} onChange={(e) => setCarry(e.target.value)} /></label>
      <label style={{ gridColumn: '1 / -1', flexDirection: 'row', alignItems: 'center', gap: 8 }}>
        <input type="checkbox" checked={atRate} onChange={(e) => setAtRate(e.target.checked)} />
        Count overtime at its rate (1.5× gives 1.5 hours off)
      </label>
      <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>Paid leave with no yearly allowance. The balance is only what is added from overtime or by hand.</p>
      <div className="row-actions" style={{ gridColumn: '1 / -1' }}>
        <button type="button" onClick={onCancel}>Cancel</button>
        <button className="primary" disabled={busy || !name.trim()}>Add type</button>
      </div>
    </form>
  );
}
