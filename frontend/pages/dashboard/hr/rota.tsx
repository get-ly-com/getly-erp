import Link from 'next/link';
import { CSSProperties, FormEvent, useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import PeakHourStaffing from '@/components/PeakHourStaffing';
import { addDays, hoursText, weekStart } from '@/components/HrWork';
import Icon from '@/components/Icon';
import SalesPerStaffHour from '@/components/SalesPerStaffHour';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import hr from '@/styles/hr.module.css';
import s from '@/styles/rota.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Staff rota: managers plan the week from shift templates, copy last week and publish it.
// People and approved leave come from HR; staff see their own published shifts and can ask for open ones.
export default function Rota() {
  return <AppShell><RotaApp /></AppShell>;
}

type Warning = { kind: string; detail: string };

const dayName = (iso: string, opts: Intl.DateTimeFormatOptions = { weekday: 'short', day: 'numeric' }) =>
  new Date(`${iso}T00:00:00`).toLocaleDateString(undefined, opts);
const shortDay = (iso: string) => dayName(iso, { day: 'numeric', month: 'short' });
const minutesBetween = (start: string, end: string) => {
  if (!start || !end) return 0;
  const [a, b] = [start, end].map((t) => Number(t.slice(0, 2)) * 60 + Number(t.slice(3, 5)));
  return b > a ? b - a : b - a + 1440;
};
const WARN_WORDS: Record<string, string> = { leave: 'Leave', double: 'Double booked', rest: 'Short rest', hours: 'Over hours' };
const blankShift = (date: string, employee: string | null) => ({
  employee_id: employee || '', template_id: '', date, start: '09:00', end: '17:00', break_minutes: 30, location: '', role: '', note: '', colour: ''
});

// Today links a shift claim to the week of its shift: ?week=2026-12-28
const askedWeek = () => {
  const week = typeof window === 'undefined' ? '' : new URLSearchParams(window.location.search).get('week') || '';
  return /^\d{4}-\d{2}-\d{2}$/.test(week) && !Number.isNaN(Date.parse(week)) ? week : '';
};

function RotaApp() {
  const [from, setFrom] = useState(() => weekStart(askedWeek() || today()));
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [setup, setSetup] = useState(false);
  const { busy, run } = useSubmit();
  const latest = useRef(0);

  const load = async (week = from) => {
    const ticket = ++latest.current;
    try {
      const result = await rpc('hr', 'rota_overview', { p_week: week });
      if (ticket !== latest.current) return;
      setData(result);
      setError('');
    } catch (err: any) {
      if (ticket === latest.current) setError(err.message);
    }
  };
  useEffect(() => { load(from); }, [from]);

  const act = (work: () => Promise<any>, done?: (result: any) => void) => run(async () => {
    try {
      const result = await work();
      await load();
      done?.(result);
      return true;
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
      return false;
    }
  });

  const tellWarnings = (title: string, warnings: Warning[] = [], detail?: string) => {
    if (warnings.length) toast.info(`${title}, with ${warnings.length === 1 ? 'a warning' : `${warnings.length} warnings`}`, { detail: warnings.map((w) => w.detail).join('. ') });
    else toast.success(title, detail ? { detail } : undefined);
  };

  const days = Array.from({ length: 7 }, (_, i) => addDays(from, i));
  const isThisWeek = from === weekStart(today());
  const head = (
    <div className="page-head">
      <div>
        <h1>Rota</h1>
        <p className="muted">Plan who works when. People and approved <Link href="/dashboard/hr/leave">leave</Link> come from HR, worked hours stay in <Link href="/dashboard/hr/attendance">Attendance</Link>.</p>
      </div>
      {data?.role === 'admin' && <button className="always" onClick={() => setSetup(true)}><Icon name="settings" size={15} /> Shift templates</button>}
    </div>
  );

  if (!data) return <div className="stack"><HrNav />{head}{error ? <ErrorNotice title="The rota didn’t load" message={error} onRetry={() => load()} /> : <SkeletonTable rows={6} columns={8} />}</div>;

  const planner = data.role === 'admin' || data.role === 'lead';
  const people: any[] = data.people;
  const shifts: any[] = data.shifts;
  const openShifts: any[] = data.open_shifts;
  const maxHours = Number(data.settings.max_weekly_hours);
  const nameOf = (id: string) => people.find((p) => p.id === id)?.name || 'Someone';
  const shiftsOn = (person: string, day: string) => shifts.filter((x) => x.employee_id === person && x.date === day);
  const leaveOn = (person: string, day: string) => data.leave.find((l: any) => l.employee_id === person && l.start_date <= day && l.end_date >= day);
  const personHours = (person: string) => shifts.filter((x) => x.employee_id === person).reduce((sum, x) => sum + Number(x.hours), 0);
  const dayHours = (day: string) => shifts.filter((x) => x.date === day).reduce((sum, x) => sum + Number(x.hours), 0);
  const dayPeople = (day: string) => new Set(shifts.filter((x) => x.date === day).map((x) => x.employee_id)).size;
  const weekHours = shifts.reduce((sum, x) => sum + Number(x.hours), 0);
  const warned = shifts.filter((x) => x.warnings.length > 0);
  const overPeople: any[] = data.person_warnings;
  const mine = shifts.filter((x) => x.employee_id === data.me);
  const pendingClaims = openShifts.flatMap((o) => o.claims.filter((c: any) => c.can_decide).map((c: any) => ({ ...c, shift: o })));

  const copyWeek = () => act(() => rpc('hr', 'rota_copy_week', { p_week: from }), (n) =>
    toast.success(n ? `Copied ${n} ${n === 1 ? 'shift' : 'shifts'} from last week` : 'Nothing new to copy', { detail: n ? 'They are drafts until you publish the week.' : 'Every shift from last week is already here.' }));
  const publish = () => act(() => rpc('hr', 'rota_publish_week', { p_week: from }), (n) =>
    toast.success('Week published', { detail: n ? `${n} ${n === 1 ? 'shift is' : 'shifts are'} now visible to staff.` : 'Nothing had changed since the last publish.' }));
  const claim = (shift: any) => act(() => rpc('hr', 'rota_claim_shift', { p_shift: shift.id, p_note: null }), () =>
    toast.success('You asked for the shift', { detail: 'Your manager will approve it or say no.' }));
  const withdraw = (c: any) => act(() => rpc('hr', 'rota_claim_cancel', { p_claim: c.id }), () => toast.success('Request withdrawn'));
  const decide = (c: any, approve: boolean) => act(() => rpc('hr', 'rota_claim_approve', { p_claim: c.id, p_approve: approve }), (result) =>
    approve ? tellWarnings(`Shift given to ${c.name}`, result?.warnings) : toast.success('Request declined', { detail: c.name }));

  const ShiftCard = ({ x }: { x: any }) => {
    const style = { '--shift': x.colour } as CSSProperties;
    const cls = `${s.shift} ${!x.published || x.changed ? s.draft : ''} ${x.warnings?.length ? s.warned : ''}`;
    const title = [`${x.start} to ${x.end}${x.overnight ? ' (ends next day)' : ''}`, x.break_minutes ? `${x.break_minutes} min break` : '', x.note, ...(x.warnings || []).map((w: Warning) => w.detail)].filter(Boolean).join('\n');
    const body = (
      <>
        <strong>{x.start}–{x.end}{x.overnight && <span title="Ends the next day"> +1</span>}</strong>
        {(x.role || x.template) && <span className={s.meta}>{x.role || x.template}</span>}
        {x.location && <span className={s.meta}>{x.location}</span>}
        {!x.published && <span className={s.meta}>Draft</span>}
        {x.published && x.changed && <span className={s.meta}>Changed, not published</span>}
        {x.warnings?.length > 0 && <span className={s.warnLine}><Icon name="warn" size={12} />{WARN_WORDS[x.warnings[0].kind]}{x.warnings.length > 1 ? ` +${x.warnings.length - 1}` : ''}</span>}
      </>
    );
    return x.can_edit
      ? <button type="button" className={`${cls} always`} style={style} title={title} aria-label={`Change shift ${x.start} to ${x.end} on ${dayName(x.date)}`} onClick={() => setEditing({ ...x, employee_id: x.employee_id || '', template_id: x.template_id || '', location: x.location || '', role: x.role || '', note: x.note || '', colour: x.template_id ? '' : x.colour })}>{body}</button>
      : <div className={cls} style={style} title={title}>{body}</div>;
  };

  return (
    <div className="stack">
      <HrNav />
      {head}
      {error && <ErrorNotice message={error} onRetry={() => load()} />}

      <div className={s.bar}>
        <div className={hr.weekNav}>
          <button className="icon-button always" aria-label="Previous week" onClick={() => setFrom(addDays(from, -7))}><Icon name="chevron-left" /></button>
          <span className={hr.weekLabel}>{shortDay(from)} to {shortDay(addDays(from, 6))}</span>
          <button className="icon-button always" aria-label="Next week" onClick={() => setFrom(addDays(from, 7))}><Icon name="chevron-right" /></button>
          {!isThisWeek && <button className="ghost small always" onClick={() => setFrom(weekStart(today()))}>This week</button>}
        </div>
        {planner && (
          <div className="row-actions">
            <button className="always" disabled={busy} onClick={copyWeek}><Icon name="copy" size={15} /> Copy last week</button>
            <button className="primary always" disabled={busy || data.draft_count === 0} onClick={publish}>
              {data.draft_count ? `Publish week (${data.draft_count} ${data.draft_count === 1 ? 'change' : 'changes'})` : 'Published'}
            </button>
          </div>
        )}
      </div>

      <div className={s.status}>
        {data.published_at
          ? <span className="badge approved">Published {new Date(data.published_at).toLocaleString(undefined, { weekday: 'short', day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' })}{data.published_by ? ` by ${data.published_by}` : ''}</span>
          : <span className="badge waiting">{planner ? 'Not published yet. Staff cannot see this week.' : 'Not published yet'}</span>}
        {planner && <span className="muted small">{hoursText(weekHours)} planned, limit {hoursText(maxHours)} a week per person, {hoursText(Number(data.settings.min_rest_hours))} rest between shifts.</span>}
      </div>

      {planner && (warned.length > 0 || overPeople.length > 0) && (
        <div className="card" role="status">
          <h3 style={{ marginTop: 0 }}><Icon name="warn" size={16} /> {warned.length + overPeople.length} {warned.length + overPeople.length === 1 ? 'thing to check' : 'things to check'}</h3>
          <ul className={s.list}>
            {overPeople.map((w: any) => <li key={`h${w.employee_id}`} className={s.warnLine}>{nameOf(w.employee_id)}: {w.detail}</li>)}
            {warned.slice(0, 12).map((x) => x.warnings.map((w: Warning, i: number) => (
              <li key={`${x.id}${i}`} className={s.warnLine}>{nameOf(x.employee_id)}, {dayName(x.date)} {x.start}: {w.detail}</li>
            )))}
          </ul>
          <p className={s.hint}>These are warnings, not blocks. Change the shift or leave it as it is.</p>
        </div>
      )}

      {planner && <PeakHourStaffing />}
      {planner && <SalesPerStaffHour />}

      {pendingClaims.length > 0 && (
        <div className="card">
          <h3 style={{ marginTop: 0 }}>Open shift requests</h3>
          <ul className={s.list}>
            {pendingClaims.map((c: any) => (
              <li key={c.id} className={s.listItem} style={{ '--shift': c.shift.colour } as CSSProperties}>
                <span><strong>{c.name}</strong> asked for {dayName(c.shift.date)} {c.shift.start}–{c.shift.end}{c.shift.role ? `, ${c.shift.role}` : ''}{c.note && <span className="muted small"> “{c.note}”</span>}</span>
                <span className="row-actions">
                  <button className="small primary always" disabled={busy} onClick={() => decide(c, true)}>Approve</button>
                  <button className="small always" disabled={busy} onClick={() => decide(c, false)}>Decline</button>
                </span>
              </li>
            ))}
          </ul>
        </div>
      )}

      {data.me && !planner && (
        <div className="card">
          <h2 style={{ marginTop: 0 }}>Your shifts</h2>
          {mine.length === 0 ? <EmptyState compact icon="clock" title="No shifts this week" line={data.published_at ? 'You are not on the rota this week.' : 'This week has not been published yet.'} /> : (
            <ul className={s.list}>
              {mine.map((x) => (
                <li key={x.id} className={s.listItem} style={{ '--shift': x.colour } as CSSProperties}>
                  <span><strong>{dayName(x.date, { weekday: 'long', day: 'numeric', month: 'short' })}</strong> {x.start} to {x.end}{x.overnight ? ' (next day)' : ''}</span>
                  <span className="muted small">{[x.role || x.template, x.location, x.break_minutes ? `${x.break_minutes} min break` : '', hoursText(x.hours)].filter(Boolean).join(' · ')}</span>
                  {x.note && <span className="small" style={{ width: '100%' }}>{x.note}</span>}
                </li>
              ))}
            </ul>
          )}
          <p className={s.hint}>{hoursText(personHours(data.me))} this week.</p>
        </div>
      )}
      {!data.me && !planner && <p className="muted">Your sign-in isn&apos;t linked to an employee, so you have no shifts. Ask an owner or admin to link it.</p>}

      {(planner || people.length > 0) && (
        <div className={`card ${s.gridWrap}`}>
          {people.length === 0 && openShifts.length === 0 ? (
            <EmptyState compact icon="hr" title="No one to plan" line={planner ? 'Add people in HR first, then plan their shifts here.' : 'You see your own shifts here.'} />
          ) : (
            <table className={s.grid}>
              <thead>
                <tr>
                  <th className={s.person}>Person</th>
                  {days.map((d) => <th key={d} className={d === today() ? s.today : ''}>{dayName(d)}</th>)}
                  <th className={s.totalCol}>Hours</th>
                </tr>
              </thead>
              <tbody>
                {people.map((p) => {
                  const total = personHours(p.id);
                  const over = total > maxHours;
                  return (
                    <tr key={p.id}>
                      <th className={s.person} scope="row"><strong>{p.name}{p.is_me ? ' (me)' : ''}</strong>{p.job_title && <span className="muted small">{p.job_title}</span>}</th>
                      {days.map((d) => {
                        const here = shiftsOn(p.id, d);
                        const away = leaveOn(p.id, d);
                        return (
                          <td key={d} className={here.length === 0 ? s.empty : ''}>
                            <div className={s.cell}>
                              {away && <span className={s.leave}>{away.type}{away.half_day ? ', half day' : ''}</span>}
                              {here.map((x) => <ShiftCard key={x.id} x={x} />)}
                              {p.can_plan && <button type="button" className={`${s.add} always`} aria-label={`Add a shift for ${p.name} on ${dayName(d)}`} onClick={() => setEditing(blankShift(d, p.id))}><Icon name="plus" size={14} /></button>}
                            </div>
                          </td>
                        );
                      })}
                      <td className={`${s.totalCol} num ${over ? s.over : ''}`} title={over ? `Over the ${hoursText(maxHours)} limit` : undefined}>{hoursText(total)}{over && <div className="small">Over</div>}</td>
                    </tr>
                  );
                })}
                {(planner || openShifts.length > 0) && (
                  <tr className={s.openRow}>
                    <th className={s.person} scope="row"><strong>Open shifts</strong><span className="muted small">Anyone can ask</span></th>
                    {days.map((d) => (
                      <td key={d}>
                        <div className={s.cell}>
                          {openShifts.filter((o) => o.date === d).map((o) => {
                            const myClaim = o.claims.find((c: any) => c.is_me && c.status === 'pending');
                            const declined = o.claims.find((c: any) => c.is_me && c.status === 'rejected');
                            const waiting = o.claims.filter((c: any) => c.status === 'pending').length;
                            return (
                              <div key={o.id} className={s.claims}>
                                <ShiftCard x={{ ...o, warnings: [] }} />
                                {planner && waiting > 0 && <span className="muted small">{waiting} {waiting === 1 ? 'request' : 'requests'}</span>}
                                {data.me && !myClaim && o.published && d >= today() && !declined && <button className="small always" disabled={busy} onClick={() => claim(o)}>Ask for it</button>}
                                {myClaim && <button className="small ghost always" disabled={busy} onClick={() => withdraw(myClaim)}>Withdraw request</button>}
                                {declined && !myClaim && <span className="muted small">Your request was declined</span>}
                              </div>
                            );
                          })}
                          {planner && <button type="button" className={`${s.add} always`} aria-label={`Add an open shift on ${dayName(d)}`} onClick={() => setEditing(blankShift(d, null))}><Icon name="plus" size={14} /></button>}
                        </div>
                      </td>
                    ))}
                    <td className={`${s.totalCol} num`}>{hoursText(openShifts.reduce((sum, o) => sum + Number(o.hours), 0))}</td>
                  </tr>
                )}
                {planner && (
                  <tr className={s.totals}>
                    <th className={s.person} scope="row">Day total</th>
                    {days.map((d) => <td key={d} className="num">{hoursText(dayHours(d))}<div className="muted small">{dayPeople(d)} {dayPeople(d) === 1 ? 'person' : 'people'}</div></td>)}
                    <td className={`${s.totalCol} num`}>{hoursText(weekHours)}</td>
                  </tr>
                )}
              </tbody>
            </table>
          )}
        </div>
      )}

      {data.templates.length > 0 && (
        <div className={s.legend} aria-label="Shift templates">
          {data.templates.map((t: any) => <span key={t.id}><span className={s.swatch} style={{ '--shift': t.colour } as CSSProperties} />{t.name} {t.start}–{t.end}</span>)}
          {planner && <span className="muted">Dashed shifts are drafts until the week is published.</span>}
        </div>
      )}
      {planner && data.templates.length === 0 && data.role === 'admin' && (
        <p className="muted">Tip: add shift templates such as Early, Late and Night so planning is one click. <button type="button" className="link" onClick={() => setSetup(true)}>Add templates</button></p>
      )}

      {editing && (
        <ShiftDrawer shift={editing} data={data} busy={busy} onClose={() => setEditing(null)}
          onSave={(form) => act(() => rpc('hr', 'rota_shift_save', { p_data: form }), (result) => {
            setEditing(null);
            tellWarnings(form.id ? 'Shift changed' : 'Shift added', result?.warnings, form.employee_id ? nameOf(form.employee_id) : 'Open shift');
          })}
          onDelete={(id) => act(() => rpc('hr', 'rota_shift_delete', { p_id: id }), () => { setEditing(null); toast.success('Shift deleted'); })} />
      )}
      {setup && data.role === 'admin' && <SetupDrawer data={data} busy={busy} act={act} onClose={() => setSetup(false)} />}
    </div>
  );
}

function ShiftDrawer({ shift, data, busy, onClose, onSave, onDelete }: {
  shift: any; data: any; busy: boolean; onClose: () => void; onSave: (form: any) => void; onDelete: (id: string) => void;
}) {
  const [form, setForm] = useState<any>(shift);
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const length = minutesBetween(form.start, form.end);
  const overnight = form.start && form.end && form.end <= form.start;
  const paid = Math.max(0, length - Number(form.break_minutes || 0));
  const plannable = data.people.filter((p: any) => p.can_plan);

  const pickTemplate = (id: string) => {
    const t = data.templates.find((x: any) => x.id === id);
    set(t ? { template_id: id, start: t.start, end: t.end, break_minutes: t.break_minutes, colour: '' } : { template_id: '' });
  };
  const submit = (event: FormEvent) => {
    event.preventDefault();
    onSave({ ...form, employee_id: form.employee_id || null, template_id: form.template_id || null, colour: form.colour || null });
  };

  return (
    <Drawer open title={shift.id ? 'Change shift' : form.employee_id ? 'Add a shift' : 'Add an open shift'} subtitle={dayName(form.date, { weekday: 'long', day: 'numeric', month: 'long' })} onClose={onClose}
      footer={<>
        {shift.id && <button type="button" className="danger" disabled={busy} onClick={async () => { if ((await confirmDialog('Delete this shift?'))) onDelete(shift.id); }}>Delete</button>}
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" form="rota-shift" disabled={busy}>Save shift</button>
      </>}>
      <form id="rota-shift" className="form-grid" onSubmit={submit}>
        <label style={{ gridColumn: '1 / -1' }}>Person
          <select value={form.employee_id} onChange={(e) => set({ employee_id: e.target.value })}>
            <option value="">Open shift, anyone can ask for it</option>
            {plannable.map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}
          </select>
        </label>
        {data.templates.length > 0 && (
          <label style={{ gridColumn: '1 / -1' }}>Shift template
            <select value={form.template_id} onChange={(e) => pickTemplate(e.target.value)}>
              <option value="">Custom times</option>
              {data.templates.map((t: any) => <option key={t.id} value={t.id}>{t.name} ({t.start} to {t.end})</option>)}
            </select>
          </label>
        )}
        <label>Day<input type="date" required value={form.date} onChange={(e) => set({ date: e.target.value })} /></label>
        <label>Break (minutes)<input type="number" min={0} max={600} step={5} value={form.break_minutes} onChange={(e) => set({ break_minutes: e.target.value })} /></label>
        <label>Starts<input type="time" required value={form.start} onChange={(e) => set({ start: e.target.value })} /></label>
        <label>Ends<input type="time" required value={form.end} onChange={(e) => set({ end: e.target.value })} /></label>
        <p className={s.hint} style={{ gridColumn: '1 / -1' }}>
          {form.start === form.end ? 'The end time must differ from the start time.' : `${hoursText(paid / 60)} paid${overnight ? ', ends the next day' : ''}.`}
        </p>
        <label>Location<input maxLength={120} placeholder="Main store" value={form.location} onChange={(e) => set({ location: e.target.value })} /></label>
        <label>Role<input maxLength={120} placeholder="Till, supervisor" value={form.role} onChange={(e) => set({ role: e.target.value })} /></label>
        <label style={{ gridColumn: '1 / -1' }}>Notes<textarea rows={3} maxLength={1000} placeholder="Optional" value={form.note} onChange={(e) => set({ note: e.target.value })} /></label>
        {!form.template_id && <label>Colour<input type="color" className={s.colour} value={form.colour || '#64748b'} onChange={(e) => set({ colour: e.target.value })} /></label>}
      </form>
      {shift.warnings?.length > 0 && (
        <ul className={s.list} style={{ marginTop: 16 }}>
          {shift.warnings.map((w: Warning, i: number) => <li key={i} className={s.warnLine}><Icon name="warn" size={14} />{w.detail}</li>)}
        </ul>
      )}
    </Drawer>
  );
}

const blankTemplate = { name: '', start: '09:00', end: '17:00', break_minutes: 30, colour: '#3b82f6' };

function SetupDrawer({ data, busy, act, onClose }: { data: any; busy: boolean; act: (work: () => Promise<any>, done?: (r: any) => void) => Promise<any>; onClose: () => void }) {
  const [form, setForm] = useState<any>(blankTemplate);
  const [rules, setRules] = useState({ max_weekly_hours: String(data.settings.max_weekly_hours), min_rest_hours: String(data.settings.min_rest_hours) });
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const overnight = form.start && form.end && form.end <= form.start;

  const saveTemplate = (event: FormEvent) => {
    event.preventDefault();
    act(() => rpc('hr', 'rota_template_save', { p_data: form }), () => { toast.success(form.id ? 'Template changed' : 'Template added', { detail: form.name }); setForm(blankTemplate); });
  };
  const removeTemplate = async (t: any) => {
    if (!(await confirmDialog(`Delete the ${t.name} template? Shifts made from it keep their times.`))) return;
    act(() => rpc('hr', 'rota_template_delete', { p_id: t.id }), () => toast.success('Template deleted', { detail: t.name }));
  };
  const saveRules = (event: FormEvent) => {
    event.preventDefault();
    act(() => rpc('hr', 'rota_settings_save', { p_data: rules }), () => toast.success('Rota rules saved'));
  };

  return (
    <Drawer open title="Shift templates" subtitle="Reusable shifts and the rules the rota checks" onClose={onClose}>
      {data.templates.length === 0 ? <p className="muted">No templates yet.</p> : (
        <ul className={s.templates}>
          {data.templates.map((t: any) => (
            <li key={t.id}>
              <span><span className={s.swatch} style={{ '--shift': t.colour } as CSSProperties} /><strong>{t.name}</strong> <span className="muted small">{t.start} to {t.end}{t.end <= t.start ? ' (next day)' : ''}, {t.break_minutes} min break</span></span>
              <span className="row-actions">
                <button className="small always" onClick={() => setForm({ ...t })}>Change</button>
                <button className="small danger always" disabled={busy} onClick={() => removeTemplate(t)}>Delete</button>
              </span>
            </li>
          ))}
        </ul>
      )}
      <form className="form-grid" onSubmit={saveTemplate}>
        <h3 style={{ gridColumn: '1 / -1', margin: 0 }}>{form.id ? `Change ${form.name || 'template'}` : 'New template'}</h3>
        <label style={{ gridColumn: '1 / -1' }}>Name<input required maxLength={80} placeholder="Early, Late, Night" value={form.name} onChange={(e) => set({ name: e.target.value })} /></label>
        <label>Starts<input type="time" required value={form.start} onChange={(e) => set({ start: e.target.value })} /></label>
        <label>Ends<input type="time" required value={form.end} onChange={(e) => set({ end: e.target.value })} /></label>
        <label>Break (minutes)<input type="number" min={0} max={600} step={5} value={form.break_minutes} onChange={(e) => set({ break_minutes: e.target.value })} /></label>
        <label>Colour<input type="color" className={s.colour} value={form.colour} onChange={(e) => set({ colour: e.target.value })} /></label>
        {overnight && <p className={s.hint} style={{ gridColumn: '1 / -1' }}>Ends the next day.</p>}
        <div className="actions" style={{ gridColumn: '1 / -1' }}>
          {form.id && <button type="button" onClick={() => setForm(blankTemplate)}>Cancel</button>}
          <button className="primary" disabled={busy}>{form.id ? 'Save template' : 'Add template'}</button>
        </div>
      </form>

      <form className="form-grid" onSubmit={saveRules} style={{ marginTop: 24 }}>
        <h3 style={{ gridColumn: '1 / -1', margin: 0 }}>Rota rules</h3>
        <label>Most hours a week<input type="number" min={1} max={168} step={0.5} required value={rules.max_weekly_hours} onChange={(e) => setRules({ ...rules, max_weekly_hours: e.target.value })} /></label>
        <label>Least rest between shifts (hours)<input type="number" min={0} max={48} step={0.5} required value={rules.min_rest_hours} onChange={(e) => setRules({ ...rules, min_rest_hours: e.target.value })} /></label>
        <p className={s.hint} style={{ gridColumn: '1 / -1' }}>The rota warns when someone goes over these. It does not stop you saving.</p>
        <div className="actions" style={{ gridColumn: '1 / -1' }}><button className="primary" disabled={busy}>Save rules</button></div>
      </form>
    </Drawer>
  );
}
