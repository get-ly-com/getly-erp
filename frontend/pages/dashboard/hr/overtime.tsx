import type React from 'react';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Overtime requests. Everyone asks for overtime before working it (pre-approval) or claims it afterwards. The line
// manager or HR approves it, at a rate of 1.0 to 2.0 times by day type. Approved hours wait here until payroll picks
// them up (hr.overtime_for_payroll) and marks them paid (hr.overtime_mark_paid).
export default function Overtime() {
  return <AppShell><OvertimeApp /></AppShell>;
}

type Tab = 'mine' | 'queue' | 'all' | 'report' | 'settings';

const KIND: Record<string, string> = { pre_approved: 'Asked before', worked: 'Claimed after' };
const DAY: Record<string, string> = { weekday: 'Weekday', rest_day: 'Rest day', public_holiday: 'Public holiday' };
const STATUS: Record<string, { label: string; badge: string }> = {
  draft: { label: 'Draft', badge: 'inactive' },
  submitted: { label: 'Waiting', badge: 'waiting' },
  approved: { label: 'Approved', badge: 'approved' },
  rejected: { label: 'Rejected', badge: 'rejected' },
  cancelled: { label: 'Cancelled', badge: 'cancelled' },
  paid: { label: 'Paid', badge: 'new' },
};
const RATES = ['1.0', '1.25', '1.5', '2.0'];
const WEEKDAYS: [number, string][] = [[1, 'Mon'], [2, 'Tue'], [3, 'Wed'], [4, 'Thu'], [5, 'Fri'], [6, 'Sat'], [7, 'Sun']];
const SOURCE: Record<string, string> = { attendance: 'from attendance', rota: 'rota plus overtime', overtime: 'overtime only' };

const hrs = (v: any) => {
  const n = Number(v) || 0;
  return `${Number.isInteger(n) ? n : n.toFixed(2).replace(/0$/, '')} h`;
};
const rate = (v: any) => `${Number(v).toFixed(2).replace(/0$/, '')}×`;
const monthLabel = (iso: string) => new Date(`${iso.slice(0, 7)}-01T00:00:00`).toLocaleDateString(undefined, { month: 'long', year: 'numeric' });
const timeText = (r: any) => (r.start_time ? `${r.start_time} to ${r.end_time}` : '');

function OvertimeApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab | null>(null);
  const [month, setMonth] = useState('');
  const [q, setQ] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [deciding, setDeciding] = useState<{ ids: string[]; approve: boolean; one?: any } | null>(null);
  const [picked, setPicked] = useState<string[]>([]);
  const { busy, run } = useSubmit();

  const load = async (m = month) => {
    try {
      const result = await rpc('hr', 'overtime_overview', m ? { p_month: `${m}-01` } : {});
      setData(result);
      setMonth((x) => x || String(result.month).slice(0, 7));
      setTab((t) => t || (result.role === 'staff' ? 'mine' : 'queue'));
      setPicked((p) => p.filter((id) => (result.requests || []).some((r: any) => r.id === id && r.can_approve)));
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

  const role = data?.role;
  const lead = role === 'hr' || role === 'lead';
  const requests: any[] = data?.requests || [];
  const mine = requests.filter((r) => r.is_mine);
  const queue = requests.filter((r) => r.can_approve);
  const needle = q.trim().toLowerCase();
  const match = (r: any) => !needle || `${r.employee} ${r.reason} ${r.status}`.toLowerCase().includes(needle);

  const head = (
    <div className="page-head">
      <div>
        <h1>Overtime</h1>
        <p className="muted">Ask before you work extra hours, or claim them after. Your manager or HR approves, and approved hours go to payroll.</p>
      </div>
      {data && (data.me || data.employees?.length > 0) && (
        <div className="row-actions">
          <button className="primary always" onClick={() => setEditing(blank(data))}><Icon name="plus" size={15} /> Request overtime</button>
        </div>
      )}
    </div>
  );

  if (!data) return <div className="stack"><HrNav />{head}{error ? <ErrorNotice title="Overtime didn’t load" message={error} onRetry={() => load()} /> : <><SkeletonStats count={4} /><SkeletonTable rows={5} columns={6} /></>}</div>;

  const s = data.stats || {};
  const cfg = data.settings || {};
  const tabs: [Tab, string][] = [
    ...(lead ? [['queue', `To approve${queue.length ? ` (${queue.length})` : ''}`] as [Tab, string]] : []),
    ['mine', 'My overtime'],
    ...(lead ? [['all', role === 'hr' ? 'All requests' : 'My team'] as [Tab, string]] : []),
    ['report', 'Reports'],
    ...(role === 'hr' ? [['settings', 'Settings'] as [Tab, string]] : []),
  ];

  const submit = (r: any) => act(() => rpc('hr', 'overtime_submit', { p_ids: [r.id] }), 'Sent for approval');
  const cancel = async (r: any) => {
    if (!(await confirmDialog(r.status === 'approved' ? `Cancel ${r.employee}’s approved overtime on ${formatDate(r.work_date)}? It will not be paid.` : 'Cancel this request?'))) return;
    act(() => rpc('hr', 'overtime_cancel', { p_id: r.id }), 'Request cancelled');
  };
  const remove = async (r: any) => {
    if (!(await confirmDialog(`Delete this request for ${formatDate(r.work_date)}? This cannot be undone.`))) return;
    act(() => rpc('hr', 'overtime_delete', { p_id: r.id }), 'Request deleted');
  };
  const changeMonth = (m: string) => { setMonth(m); if (m) load(m); };

  return (
    <div className="stack">
      <HrNav />
      {head}
      {error && <ErrorNotice message={error} onRetry={() => load()} />}

      <div className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'wrap' }}>
        <label className="muted small" style={{ display: 'flex', gap: 8, alignItems: 'center' }}>Month
          <input type="month" value={month} onChange={(e) => changeMonth(e.target.value)} style={{ width: 'auto' }} />
        </label>
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">{lead ? 'Waiting for you' : 'Waiting for approval'}</div><div className="stat-value" style={s.pending ? { color: 'var(--warn)' } : undefined}>{s.pending ?? 0}</div><div className="muted">{lead ? 'Requests you can approve' : 'Your requests sent for approval'}</div></div>
        <div className="card"><div className="stat-label">Approved hours</div><div className="stat-value">{hrs(s.approved_hours)}</div><div className="muted">{hrs(Number(s.weighted_hours).toFixed(2))} at rate, {hrs(s.unpaid_hours)} not yet paid</div></div>
        <div className="card"><div className="stat-label">Over the monthly cap</div><div className="stat-value" style={Number(s.over_cap_hours) > 0 ? { color: 'var(--danger)' } : undefined}>{s.over_cap_hours == null ? 'No cap' : hrs(s.over_cap_hours)}</div><div className="muted">{s.over_cap_hours == null ? (role === 'hr' ? 'Set one in Settings' : 'No cap is set') : `${s.over_cap_people} ${s.over_cap_people === 1 ? 'person' : 'people'} over ${hrs(cfg.monthly_cap_hours)}`}</div></div>
        <div className="card"><div className="stat-label">Cost estimate</div><div className="stat-value">{money(s.cost)}</div><div className="muted">{s.cost_missing ? `${s.cost_missing} ${s.cost_missing === 1 ? 'person has' : 'people have'} no pay rate set` : 'Hours × rate × hourly pay'}</div></div>
      </div>

      {!data.me && <p className="muted small">You do not have an employee record in this company, so you cannot claim overtime for yourself.{lead ? ' You can still record it for others.' : ' Ask HR to add you.'}</p>}
      {cfg.require_pre_approval && <p className="muted small"><Icon name="info" size={14} /> Overtime must be approved before it is worked. Ask for pre-approval first.</p>}

      <div className="tabs" role="tablist">
        {tabs.map(([key, label]) => (
          <button key={key} role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
        ))}
      </div>

      {(tab === 'all' || tab === 'queue') && (
        <input type="search" aria-label="Search" placeholder="Search person or reason" value={q} onChange={(e) => setQ(e.target.value)} style={{ maxWidth: 360 }} />
      )}

      {tab === 'queue' && lead && (
        <Queue rows={queue.filter(match)} picked={picked} setPicked={setPicked} busy={busy}
          onApprove={(ids, one) => setDeciding({ ids, approve: true, one })} onReject={(ids, one) => setDeciding({ ids, approve: false, one })}
          onBulkApprove={async (ids) => {
            if (!(await confirmDialog(`Approve ${ids.length} ${ids.length === 1 ? 'request' : 'requests'} at the rates shown?`))) return;
            act(() => rpc('hr', 'overtime_decide', { p_ids: ids, p_approve: true, p_note: null, p_multiplier: null }),
              (res) => `${res.decided} approved`, (res) => (res.skipped ? `${res.skipped} skipped because they changed or are not yours to approve` : undefined))
              .then((ok) => { if (ok) setPicked([]); });
          }} />
      )}

      {tab === 'mine' && (
        mine.length === 0 ? (
          <div className="card"><EmptyState icon="clock" title="No overtime yet" line="Ask before you work extra hours, or claim hours you have already worked. Your manager is told when you send it."
            action={data.me ? { label: 'Request overtime', onClick: () => setEditing(blank(data)) } : undefined} /></div>
        ) : <RequestTable rows={mine} showPerson={false} busy={busy} onEdit={(r) => setEditing(fromRow(r))} onSubmit={submit} onCancel={cancel} onDelete={remove} />
      )}

      {tab === 'all' && lead && (
        requests.length === 0 ? <div className="card"><EmptyState compact icon="clock" title="No overtime requests yet" /></div>
          : <RequestTable rows={requests.filter(match)} showPerson busy={busy} onEdit={(r) => setEditing(fromRow(r))} onSubmit={submit} onCancel={cancel} onDelete={remove}
              onDecide={(r) => setDeciding({ ids: [r.id], approve: true, one: r })} />
      )}

      {tab === 'report' && <Report rows={data.report || []} lead={lead} capSet={cfg.monthly_cap_hours != null} />}

      {tab === 'settings' && role === 'hr' && (
        <Settings cfg={cfg} busy={busy} holidays={data.holidays || []}
          onSave={(form) => act(() => rpc('hr', 'overtime_settings_save', { p_data: form }), 'Overtime settings saved')} />
      )}

      {editing && <RequestDrawer start={editing} data={data} busy={busy} onClose={() => setEditing(null)}
        onSave={async (form) => {
          const ok = await act(() => rpc('hr', 'overtime_save', { p_data: form }),
            (res) => (res.status === 'submitted' ? 'Sent for approval' : 'Saved as a draft'),
            (res) => (res.warnings?.length ? res.warnings.join('. ') : undefined));
          if (ok) setEditing(null);
        }} />}

      {deciding && <DecideDrawer job={deciding} busy={busy} onClose={() => setDeciding(null)}
        onSave={async (note, multiplier) => {
          const ok = await act(() => rpc('hr', 'overtime_decide', { p_ids: deciding.ids, p_approve: deciding.approve, p_note: note || null, p_multiplier: multiplier || null }),
            (res) => `${res.decided} ${deciding.approve ? 'approved' : 'rejected'}`,
            (res) => (res.skipped ? `${res.skipped} skipped because they changed or are not yours to approve` : undefined));
          if (ok) { setDeciding(null); setPicked([]); }
        }} />}
    </div>
  );
}

const blank = (data: any) => ({
  employee_id: data.me || data.employees?.[0]?.id || '', kind: 'worked', work_date: data.today, use_times: true,
  start_time: '', end_time: '', hours: '', reason: '', shift_id: '', multiplier: '',
});
const fromRow = (r: any) => ({
  id: r.id, employee_id: r.employee_id, kind: r.kind, work_date: r.work_date, use_times: !!r.start_time, start_time: r.start_time || '',
  end_time: r.end_time || '', hours: r.start_time ? '' : String(r.hours), reason: r.reason, shift_id: r.shift_id || '',
  multiplier: String(Number(r.multiplier)), status: r.status,
});

function Warnings({ r }: { r: any }) {
  const out: React.JSX.Element[] = [];
  if (r.month_total?.over) out.push(<span key="m" className="badge overdue" title={`${hrs(r.month_total.hours)} this month, cap ${hrs(r.month_total.cap)}`}>Over monthly cap</span>);
  if (r.week?.over) out.push(<span key="w" className="badge overdue" title={`Week of ${formatDate(r.week.week_start)}, ${SOURCE[r.week.source]}`}>{hrs(r.week.hours)} week, over {hrs(r.week.limit)}</span>);
  return out.length ? <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', marginTop: 4 }}>{out}</div> : null;
}

function Queue({ rows, picked, setPicked, busy, onApprove, onReject, onBulkApprove }: {
  rows: any[]; picked: string[]; setPicked: (v: string[]) => void; busy: boolean;
  onApprove: (ids: string[], one?: any) => void; onReject: (ids: string[], one?: any) => void; onBulkApprove: (ids: string[]) => void;
}) {
  if (rows.length === 0) return <div className="card"><EmptyState tone="done" icon="inbox" title="Nothing to approve" line="Overtime sent to you for approval shows here." /></div>;
  const all = rows.every((r) => picked.includes(r.id));
  const toggle = (id: string) => setPicked(picked.includes(id) ? picked.filter((x) => x !== id) : [...picked, id]);
  const pickedHours = rows.filter((r) => picked.includes(r.id)).reduce((t, r) => t + Number(r.hours), 0);
  return (
    <div className="card table-wrap">
      <div className="row-actions" style={{ justifyContent: 'space-between', flexWrap: 'wrap', marginBottom: 8 }}>
        <span className="muted small">{picked.length ? `${picked.length} chosen, ${hrs(pickedHours)}` : 'Choose requests to approve several at once'}</span>
        <div className="row-actions">
          <button className="small" disabled={busy || !picked.length} onClick={() => onReject(picked)}>Reject</button>
          <button className="small primary" disabled={busy || !picked.length} onClick={() => onBulkApprove(picked)}><Icon name="check" size={14} /> Approve {picked.length || ''}</button>
        </div>
      </div>
      <table>
        <thead><tr>
          <th style={{ width: 32 }}><input type="checkbox" aria-label="Choose all" checked={all} onChange={() => setPicked(all ? [] : rows.map((r) => r.id))} /></th>
          <th>Person</th><th>Date</th><th>Hours</th><th>Rate</th><th>Reason</th><th />
        </tr></thead>
        <tbody>
          {rows.map((r) => (
            <tr key={r.id}>
              <td><input type="checkbox" aria-label={`Choose ${r.employee} ${r.work_date}`} checked={picked.includes(r.id)} onChange={() => toggle(r.id)} /></td>
              <td className="wrap"><b>{r.employee}</b>{r.job_title && <div className="muted small">{r.job_title}</div>}</td>
              <td>{formatDate(r.work_date)}<div className="muted small">{KIND[r.kind]}</div></td>
              <td>{hrs(r.hours)}{r.start_time && <div className="muted small">{timeText(r)}</div>}</td>
              <td>{rate(r.multiplier)}<div className="muted small">{DAY[r.day_type]}</div></td>
              <td className="wrap small">{r.reason}{r.shift && <div className="muted">After shift {r.shift}</div>}<Warnings r={r} /></td>
              <td className="row-actions">
                <button className="small" disabled={busy} onClick={() => onReject([r.id], r)}>Reject</button>
                <button className="small primary" disabled={busy} onClick={() => onApprove([r.id], r)}>Approve</button>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function RequestTable({ rows, showPerson, busy, onEdit, onSubmit, onCancel, onDelete, onDecide }: {
  rows: any[]; showPerson: boolean; busy: boolean; onEdit: (r: any) => void; onSubmit: (r: any) => void;
  onCancel: (r: any) => void; onDelete: (r: any) => void; onDecide?: (r: any) => void;
}) {
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr>{showPerson && <th>Person</th>}<th>Date</th><th>Hours</th><th>Rate</th><th>Reason</th><th>Status</th><th /></tr></thead>
        <tbody>
          {rows.map((r) => (
            <tr key={r.id}>
              {showPerson && <td className="wrap"><b>{r.employee}</b>{r.manager && <div className="muted small">Manager: {r.manager}</div>}</td>}
              <td>{formatDate(r.work_date)}<div className="muted small">{KIND[r.kind]}</div></td>
              <td>{hrs(r.hours)}{r.start_time && <div className="muted small">{timeText(r)}</div>}</td>
              <td>{rate(r.multiplier)}<div className="muted small">{DAY[r.day_type]}{r.cost != null && `, ${money(r.cost)}`}</div></td>
              <td className="wrap small">{r.reason}{r.shift && <div className="muted">After shift {r.shift}</div>}<Warnings r={r} /></td>
              <td className="wrap">
                <span className={`badge ${STATUS[r.status]?.badge}`}>{STATUS[r.status]?.label}</span>
                {r.decided_by && ['approved', 'rejected', 'paid'].includes(r.status) && <div className="muted small">{r.status === 'rejected' ? 'Rejected' : 'Approved'} by {r.decided_by}, {formatDate(r.decided_at)}</div>}
                {r.decision_note && <div className="muted small">“{r.decision_note}”</div>}
                {r.status === 'paid' && r.pay_run && <div className="muted small">{r.pay_run}</div>}
              </td>
              <td className="row-actions">
                {r.can_approve && onDecide && <button className="small primary" disabled={busy} onClick={() => onDecide(r)}>Decide</button>}
                {r.can_submit && <button className="small primary" disabled={busy} onClick={() => onSubmit(r)}>Send</button>}
                {r.can_edit && <button className="small" disabled={busy} onClick={() => onEdit(r)}>Edit</button>}
                {r.can_cancel && <button className="small ghost" disabled={busy} onClick={() => onCancel(r)}>Cancel</button>}
                {r.can_delete && r.status !== 'approved' && <button className="small ghost" disabled={busy} onClick={() => onDelete(r)} aria-label={`Delete request for ${r.work_date}`}>Delete</button>}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function Report({ rows, lead, capSet }: { rows: any[]; lead: boolean; capSet: boolean }) {
  const [person, setPerson] = useState('');
  const people = useMemo(() => Array.from(new Map(rows.map((r) => [r.employee_id, r.employee])).entries()).sort((a, b) => a[1].localeCompare(b[1])), [rows]);
  const shown = rows.filter((r) => !person || r.employee_id === person);
  if (rows.length === 0) return <div className="card"><EmptyState compact icon="analytics" title="Nothing to report yet" line="Approved and waiting overtime for the last 12 months shows here, by person and month." /></div>;
  const total = shown.reduce((t, r) => ({ hours: t.hours + Number(r.hours), weighted: t.weighted + Number(r.weighted_hours), paid: t.paid + Number(r.paid_hours),
    pending: t.pending + Number(r.pending_hours), cost: t.cost + Number(r.cost || 0) }), { hours: 0, weighted: 0, paid: 0, pending: 0, cost: 0 });
  return (
    <div className="card table-wrap">
      <div className="row-actions" style={{ justifyContent: 'space-between', flexWrap: 'wrap', marginBottom: 8 }}>
        <h2 style={{ margin: 0 }}>By person and month</h2>
        {lead && people.length > 1 && (
          <select aria-label="Person" value={person} onChange={(e) => setPerson(e.target.value)} style={{ width: 'auto' }}>
            <option value="">Everyone</option>
            {people.map(([id, name]) => <option key={id} value={id}>{name}</option>)}
          </select>
        )}
      </div>
      <table>
        <thead><tr><th>Month</th>{lead && <th>Person</th>}<th>Approved</th><th>At rate</th><th>Paid</th><th>Waiting</th><th>Cost estimate</th></tr></thead>
        <tbody>
          {shown.map((r) => (
            <tr key={`${r.employee_id}-${r.month}`}>
              <td>{monthLabel(r.month)}</td>
              {lead && <td className="wrap">{r.employee}</td>}
              <td>{hrs(r.hours)}{r.over_cap && <span className="badge overdue" style={{ marginLeft: 6 }}>Over cap</span>}</td>
              <td>{hrs(r.weighted_hours)}</td>
              <td>{hrs(r.paid_hours)}</td>
              <td>{Number(r.pending_hours) ? hrs(r.pending_hours) : <span className="muted">None</span>}</td>
              <td>{r.cost != null ? money(r.cost) : <span className="muted">No pay rate</span>}</td>
            </tr>
          ))}
        </tbody>
        <tfoot><tr>
          <th>Total</th>{lead && <th />}<th>{hrs(total.hours.toFixed(2))}</th><th>{hrs(total.weighted.toFixed(2))}</th><th>{hrs(total.paid.toFixed(2))}</th>
          <th>{hrs(total.pending.toFixed(2))}</th><th>{money(total.cost)}</th>
        </tr></tfoot>
      </table>
      {!capSet && <p className="muted small">No monthly cap is set, so nothing is flagged as over the cap.</p>}
    </div>
  );
}

// Client-side preview of the day type and rate the server will set
function dayTypeOf(date: string, cfg: any, holidays: any[]) {
  if (!date) return null;
  const h = holidays.find((x) => x.date === date);
  if (h) return { type: 'public_holiday', name: h.name, rate: cfg.holiday_multiplier };
  const dow = ((new Date(`${date}T00:00:00`).getDay() + 6) % 7) + 1;
  if ((cfg.rest_days || []).includes(dow)) return { type: 'rest_day', rate: cfg.rest_day_multiplier };
  return { type: 'weekday', rate: cfg.weekday_multiplier };
}

function hoursBetween(a: string, b: string) {
  if (!a || !b) return 0;
  const [ah, am] = a.split(':').map(Number);
  const [bh, bm] = b.split(':').map(Number);
  let mins = bh * 60 + bm - (ah * 60 + am);
  if (mins <= 0) mins += 1440;
  return Math.round((mins / 60) * 100) / 100;
}

function RequestDrawer({ start, data, busy, onClose, onSave }: { start: any; data: any; busy: boolean; onClose: () => void; onSave: (form: any) => void }) {
  const [form, setForm] = useState<any>(start);
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const cfg = data.settings || {};
  const hr = data.role === 'hr';
  const people = (data.employees || []).filter((e: any) => !e.left || e.id === start.employee_id);
  const shifts = (data.shifts || []).filter((x: any) => x.employee_id === form.employee_id && x.date === form.work_date);
  const day = dayTypeOf(form.work_date, cfg, data.holidays || []);
  const hours = form.use_times ? hoursBetween(form.start_time, form.end_time) : Number(form.hours) || 0;
  const mult = Number(form.multiplier || day?.rate || 1);
  const blocked = form.kind === 'worked' && cfg.require_pre_approval && !hr && (!start.id || start.kind !== 'worked' || start.status === 'draft');
  const past = form.work_date && form.work_date < data.today;
  const future = form.work_date && form.work_date > data.today;
  const submit = (send: boolean) => {
    const el = typeof document !== 'undefined' ? (document.getElementById('ot-form') as HTMLFormElement | null) : null;
    if (el && !el.reportValidity()) return;
    onSave({
      id: form.id, employee_id: form.employee_id, kind: form.kind, work_date: form.work_date, reason: form.reason, shift_id: form.shift_id || null,
      start_time: form.use_times ? form.start_time : null, end_time: form.use_times ? form.end_time : null,
      hours: form.use_times ? null : form.hours, multiplier: hr && form.multiplier ? form.multiplier : null, submit: send,
    });
  };
  const pickShift = (id: string) => {
    const sh = shifts.find((x: any) => x.id === id);
    set({ shift_id: id, ...(sh && form.use_times && !form.start_time ? { start_time: sh.end_time } : {}) });
  };
  return (
    <Drawer open title={start.id ? 'Edit overtime request' : 'Request overtime'} subtitle={start.status === 'submitted' ? 'Already sent. Changes keep it waiting for approval.' : 'Ask before, or claim after'} onClose={onClose}
      footer={<>
        <button type="button" onClick={onClose}>Cancel</button>
        {start.status !== 'submitted' && <button type="button" disabled={busy || blocked} onClick={() => submit(false)}>Save draft</button>}
        <button type="button" className="primary" disabled={busy || blocked} onClick={() => submit(true)}>{start.status === 'submitted' ? 'Save' : 'Send for approval'}</button>
      </>}>
      <form id="ot-form" className="form-grid" onSubmit={(e: FormEvent) => { e.preventDefault(); submit(true); }}>
        {people.length > 1 || !people.some((p: any) => p.is_me) ? (
          <label style={{ gridColumn: '1 / -1' }}>For
            <select required value={form.employee_id} disabled={!!start.id} onChange={(e) => set({ employee_id: e.target.value, shift_id: '' })}>
              {!form.employee_id && <option value="">Choose a person</option>}
              {people.map((p: any) => <option key={p.id} value={p.id}>{p.is_me ? `${p.name} (me)` : p.name}{p.job_title ? `, ${p.job_title}` : ''}</option>)}
            </select>
          </label>
        ) : null}
        <fieldset style={{ gridColumn: '1 / -1', border: 0, padding: 0, margin: 0 }}>
          <legend className="small">Type</legend>
          <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
            <label style={{ flexDirection: 'row', alignItems: 'center', gap: 6 }}><input type="radio" name="kind" checked={form.kind === 'pre_approved'} onChange={() => set({ kind: 'pre_approved', work_date: form.work_date < data.today ? data.today : form.work_date })} /> Asking before I work it</label>
            <label style={{ flexDirection: 'row', alignItems: 'center', gap: 6 }}><input type="radio" name="kind" checked={form.kind === 'worked'} onChange={() => set({ kind: 'worked', work_date: form.work_date > data.today ? data.today : form.work_date })} /> Claiming hours already worked</label>
          </div>
        </fieldset>
        {blocked && <p className="small" style={{ gridColumn: '1 / -1', color: 'var(--warn)' }}>Your company asks for overtime to be approved before it is worked. Ask for pre-approval instead, or ask HR to record it.</p>}
        <label>Date<input type="date" required value={form.work_date} min={form.kind === 'pre_approved' ? data.today : undefined} max={form.kind === 'worked' ? data.today : undefined}
          onChange={(e) => set({ work_date: e.target.value, shift_id: '' })} />
          {form.kind === 'pre_approved' && past && <span className="small" style={{ color: 'var(--danger)' }}>Pre-approval is for a date not yet worked</span>}
          {form.kind === 'worked' && future && <span className="small" style={{ color: 'var(--danger)' }}>Claim it once it is worked</span>}
        </label>
        <label>Enter as
          <select value={form.use_times ? 'times' : 'hours'} onChange={(e) => set({ use_times: e.target.value === 'times' })}>
            <option value="times">Start and end time</option>
            <option value="hours">Number of hours</option>
          </select>
        </label>
        {form.use_times ? (
          <>
            <label>Start<input type="time" required value={form.start_time} onChange={(e) => set({ start_time: e.target.value })} /></label>
            <label>End<input type="time" required value={form.end_time} onChange={(e) => set({ end_time: e.target.value })} />
              {form.start_time && form.end_time && form.end_time <= form.start_time && <span className="muted small">Runs past midnight</span>}
            </label>
          </>
        ) : (
          <label>Hours<input type="number" required min={0.25} max={16} step={0.25} inputMode="decimal" value={form.hours} onChange={(e) => set({ hours: e.target.value })} /></label>
        )}
        {shifts.length > 0 && (
          <label style={{ gridColumn: '1 / -1' }}>Rota shift
            <select value={form.shift_id} onChange={(e) => pickShift(e.target.value)}>
              <option value="">Not linked to a shift</option>
              {shifts.map((x: any) => <option key={x.id} value={x.id}>{x.start_time} to {x.end_time}{x.role ? `, ${x.role}` : ''}{x.location ? ` at ${x.location}` : ''}</option>)}
            </select>
            <span className="muted small">Optional. Link the shift this overtime extends.</span>
          </label>
        )}
        <label style={{ gridColumn: '1 / -1' }}>Reason<textarea required rows={3} maxLength={1000} placeholder="Month-end close, covering a sick colleague, urgent customer order" value={form.reason} onChange={(e) => set({ reason: e.target.value })} /></label>
        {hr && (
          <label>Rate
            <select value={form.multiplier} onChange={(e) => set({ multiplier: e.target.value })}>
              <option value="">Default for the day ({day ? rate(day.rate) : 'by date'})</option>
              {RATES.map((x) => <option key={x} value={x}>{x}×</option>)}
            </select>
          </label>
        )}
        {day && (
          <p className="muted small" style={{ gridColumn: '1 / -1' }}>
            {DAY[day.type]}{day.name ? ` (${day.name})` : ''}, paid at {rate(mult)}.{hours > 0 && ` ${hrs(hours)} counts as ${hrs((hours * mult).toFixed(2))} for pay.`}
            {hours > 16 && <span style={{ color: 'var(--danger)' }}> One request can be at most 16 hours.</span>}
            {!hr && ' Your approver can change the rate.'}
          </p>
        )}
      </form>
    </Drawer>
  );
}

function DecideDrawer({ job, busy, onClose, onSave }: { job: { ids: string[]; approve: boolean; one?: any }; busy: boolean; onClose: () => void; onSave: (note: string, multiplier: string) => void }) {
  const [approve, setApprove] = useState(job.approve);
  const [note, setNote] = useState('');
  const [multiplier, setMultiplier] = useState('');
  const r = job.one;
  const submit = (event: FormEvent) => { event.preventDefault(); onSave(note.trim(), approve ? multiplier : ''); };
  return (
    <Drawer open title={job.ids.length > 1 ? `${approve ? 'Approve' : 'Reject'} ${job.ids.length} requests` : approve ? 'Approve overtime' : 'Reject overtime'}
      subtitle={r ? `${r.employee}, ${formatDate(r.work_date)}, ${hrs(r.hours)}` : undefined} onClose={onClose}
      footer={<>
        <button type="button" onClick={onClose}>Cancel</button>
        <button className={approve ? 'primary' : 'danger'} form="ot-decide" disabled={busy || (!approve && !note.trim())}>{approve ? 'Approve' : 'Reject'}</button>
      </>}>
      <form id="ot-decide" className="form-grid" onSubmit={submit}>
        {r && (
          <div style={{ gridColumn: '1 / -1' }} className="small">
            <p style={{ margin: '0 0 4px' }}><b>{KIND[r.kind]}</b>, {DAY[r.day_type]}, {timeText(r) || hrs(r.hours)} at {rate(r.multiplier)}{r.cost != null ? `, about ${money(r.cost)}` : ''}</p>
            <p className="muted" style={{ margin: 0 }}>{r.reason}</p>
            {r.week && <p className="muted" style={{ margin: '4px 0 0' }}>Week of {formatDate(r.week.week_start)}: {hrs(r.week.hours)} ({SOURCE[r.week.source]}), limit {hrs(r.week.limit)}.{r.week.over ? ' Over the weekly limit.' : ''}</p>}
            {r.month_total && <p className="muted" style={{ margin: '4px 0 0' }}>This month: {hrs(r.month_total.hours)} of overtime{r.month_total.cap != null ? `, cap ${hrs(r.month_total.cap)}` : ''}.{r.month_total.over ? ' Over the cap.' : ''}</p>}
          </div>
        )}
        {job.one && (
          <label style={{ gridColumn: '1 / -1' }}>Decision
            <select value={approve ? 'approve' : 'reject'} onChange={(e) => setApprove(e.target.value === 'approve')}>
              <option value="approve">Approve</option>
              <option value="reject">Reject</option>
            </select>
          </label>
        )}
        {approve && (
          <label>Rate
            <select value={multiplier} onChange={(e) => setMultiplier(e.target.value)}>
              <option value="">{r ? `Keep ${rate(r.multiplier)}` : 'Keep each request’s rate'}</option>
              {RATES.map((x) => <option key={x} value={x}>{x}×</option>)}
            </select>
          </label>
        )}
        <label style={{ gridColumn: '1 / -1' }}>{approve ? 'Note (optional)' : 'Reason for rejecting'}
          <textarea rows={3} maxLength={1000} required={!approve} placeholder={approve ? 'Thanks for covering' : 'Not needed, the order moved to next week'} value={note} onChange={(e) => setNote(e.target.value)} />
        </label>
        <p className="muted small" style={{ gridColumn: '1 / -1' }}>The person sees the decision and the note. Approved hours wait for the next pay run.</p>
      </form>
    </Drawer>
  );
}

function Settings({ cfg, busy, holidays, onSave }: { cfg: any; busy: boolean; holidays: any[]; onSave: (form: any) => void }) {
  const [form, setForm] = useState<any>({
    weekday_multiplier: String(Number(cfg.weekday_multiplier)), rest_day_multiplier: String(Number(cfg.rest_day_multiplier)),
    holiday_multiplier: String(Number(cfg.holiday_multiplier)), rest_days: cfg.rest_days || [6, 7],
    monthly_cap_hours: cfg.monthly_cap_hours ?? '', weekly_limit_hours: String(Number(cfg.weekly_limit_hours)), require_pre_approval: !!cfg.require_pre_approval,
  });
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const rateSelect = (key: string) => (
    <select value={form[key]} onChange={(e) => set({ [key]: e.target.value })}>
      {RATES.map((x) => <option key={x} value={String(Number(x))}>{x}×</option>)}
    </select>
  );
  const toggleDay = (d: number) => set({ rest_days: form.rest_days.includes(d) ? form.rest_days.filter((x: number) => x !== d) : [...form.rest_days, d].sort() });
  const upcoming = holidays.filter((h) => h.date >= new Date().toISOString().slice(0, 10)).slice(0, 4);
  const submit = (event: FormEvent) => { event.preventDefault(); onSave({ ...form, monthly_cap_hours: form.monthly_cap_hours === '' ? null : form.monthly_cap_hours }); };
  return (
    <form className="card form-grid" onSubmit={submit}>
      <h2 style={{ gridColumn: '1 / -1', margin: 0 }}>Overtime settings</h2>
      {!cfg.saved && <p className="muted small" style={{ gridColumn: '1 / -1' }}>These are the defaults{cfg.seeded_from_guarding ? ', with the weekday rate taken from your guarding pay rules' : ''}. Save to keep them.</p>}
      <label>Weekday rate{rateSelect('weekday_multiplier')}</label>
      <label>Rest day rate{rateSelect('rest_day_multiplier')}</label>
      <label>Public holiday rate{rateSelect('holiday_multiplier')}
        <span className="muted small">{holidays.length ? `Uses your public holidays list${upcoming.length ? `, next: ${upcoming.map((h) => `${h.name} ${formatDate(h.date)}`).join(', ')}` : ''}` : 'No public holidays are set up yet. Add them in HR settings.'}</span>
      </label>
      <fieldset style={{ gridColumn: '1 / -1', border: 0, padding: 0, margin: 0 }}>
        <legend className="small">Rest days</legend>
        <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap' }}>
          {WEEKDAYS.map(([d, label]) => (
            <label key={d} style={{ flexDirection: 'row', alignItems: 'center', gap: 6 }}><input type="checkbox" checked={form.rest_days.includes(d)} onChange={() => toggleDay(d)} /> {label}</label>
          ))}
        </div>
      </fieldset>
      <label>Monthly cap per person (hours)<input type="number" min={1} max={300} step={0.5} placeholder="No cap" value={form.monthly_cap_hours} onChange={(e) => set({ monthly_cap_hours: e.target.value })} />
        <span className="muted small">A warning, not a block. Leave empty for no cap.</span>
      </label>
      <label>Weekly working time warning (hours)<input type="number" required min={1} max={168} step={0.5} value={form.weekly_limit_hours} onChange={(e) => set({ weekly_limit_hours: e.target.value })} />
        <span className="muted small">48 is the EU Working Time Directive limit, which is an average over 17 weeks. This warns on a single week, using attendance, else the rota plus overtime, else overtime alone.</span>
      </label>
      <label style={{ gridColumn: '1 / -1', flexDirection: 'row', alignItems: 'center', gap: 8 }}>
        <input type="checkbox" checked={form.require_pre_approval} onChange={(e) => set({ require_pre_approval: e.target.checked })} />
        Overtime must be approved before it is worked
      </label>
      <p className="muted small" style={{ gridColumn: '1 / -1', marginTop: -8 }}>When on, staff can only ask for pre-approval. HR can still record worked overtime.</p>
      <div className="row-actions" style={{ gridColumn: '1 / -1' }}>
        <button className="primary" disabled={busy}>Save settings</button>
      </div>
    </form>
  );
}
