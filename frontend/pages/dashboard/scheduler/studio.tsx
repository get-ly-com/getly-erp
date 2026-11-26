import { useRouter } from 'next/router';
import { FormEvent, useState } from 'react';
import AppShell from '@/components/AppShell';
import { act, Field, Table, Tabs, useRpc } from '@/components/IndustryTools';
import Modal from '@/components/Modal';
import SchedulerNav, { addDays } from '@/components/SchedulerNav';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Stat from '@/components/ui/Stat';
import { toast } from '@/components/Toast';
import sc from '@/styles/scheduler.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Fitness and studio: class timetable with capacity and waitlist, memberships and class packs,
// late-cancel and no-show fees, and staff commission and tips. Every place taken is an ordinary
// Scheduler booking, so the calendar, public booking page and HR commissions all see it.
export default function Studio() {
  return <AppShell><StudioPage /></AppShell>;
}

const TABS: [string, string][] = [['timetable', 'Timetable'], ['members', 'Memberships'], ['fees', 'Fees and saved cards'], ['earnings', 'Commission and tips'], ['rules', 'Class rules']];
const CHARGE: Record<string, [string, string]> = {
  none: ['No saved card', 'draft'], queued: ['Charging soon', 'pending'], charging: ['Charging', 'pending'],
  charged: ['Charged to card', 'paid'], needs_customer: ['Send pay link', 'overdue'], failed: ['Charge failed', 'overdue']
};
const when = (iso: string) => new Date(iso).toLocaleString(undefined, { weekday: 'short', day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });
const STATUS_BADGE: Record<string, string> = { active: 'paid', frozen: 'draft', cancelled: 'overdue', expired: 'overdue' };

function StudioPage() {
  const router = useRouter();
  const tab = typeof router.query.tab === 'string' && TABS.some(([k]) => k === router.query.tab) ? router.query.tab : 'timetable';
  const setTab = (k: string) => router.replace({ pathname: router.pathname, query: { tab: k } }, undefined, { shallow: true });
  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head">
        <div><h1>Studio</h1><p className="muted">Classes with limited places and a waitlist, memberships and class packs that use credits, late-cancel and no-show fees, and what each instructor earns.</p></div>
      </div>
      <Tabs tabs={TABS} value={tab} onChange={setTab} label="Studio sections" panelId="studio-panel" />
      <div id="studio-panel" role="tabpanel">
        {tab === 'timetable' && <Timetable />}
        {tab === 'members' && <Members />}
        {tab === 'fees' && <Fees />}
        {tab === 'earnings' && <Earnings />}
        {tab === 'rules' && <Rules />}
      </div>
    </div>
  );
}

// ---------- Timetable ----------
function Timetable() {
  const [from, setFrom] = useState(today());
  const tt = useRpc<any>('scheduler', 'studio_timetable', { p_from: from, p_days: 7 }, [from]);
  const members = useRpc<any>('scheduler', 'studio_members');
  const [adding, setAdding] = useState(false);
  const [open, setOpen] = useState<any>(null);
  const classes: any[] = tt.data?.classes || [];
  const live = classes.filter((c) => c.status === 'scheduled');
  const places = live.reduce((n, c) => n + c.capacity, 0);
  const taken = live.reduce((n, c) => n + Number(c.taken), 0);
  const waiting = live.reduce((n, c) => n + Number(c.waiting), 0);
  return (
    <div className="stack">
      <ErrorNotice message={tt.error} onRetry={tt.reload} />
      <div className="stats">
        <Stat label="Classes this week" value={<span className={sc.num}>{live.length}</span>} />
        <Stat label="Places booked" value={<span className={sc.num}>{taken} of {places}</span>} />
        <Stat label="Fill rate" value={<span className={sc.num}>{places ? Math.round((100 * taken) / places) : 0}%</span>} />
        <Stat label="On waitlists" value={<span className={sc.num}>{waiting}</span>} tone={waiting ? 'warn' : undefined} />
      </div>
      <div className={sc.phoneTargets} style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
        <button onClick={() => setFrom(addDays(from, -7))} aria-label="Previous week"><Icon name="chevron-left" size={16} />Previous</button>
        <span>Week from {formatDate(from)}</span>
        <button onClick={() => setFrom(addDays(from, 7))} aria-label="Next week">Next<Icon name="chevron-right" size={16} /></button>
        {tt.data?.can_edit && <button className="primary" onClick={() => setAdding(true)}><Icon name="plus" size={16} />Add a class</button>}
      </div>
      {!tt.data ? (tt.error ? null : <div role="status" aria-label="Loading classes"><SkeletonTable rows={5} columns={5} /></div>) : (
        <Table empty="No classes this week. Add one, or set a group service (more than one place) in Services first." rows={classes}
          emptyAction={tt.data.can_edit ? { label: 'Add a class', onClick: () => setAdding(true) } : undefined}
          columns={[
            { label: 'When', render: (c) => <button className="link" onClick={() => setOpen(c)}>{when(c.starts_at)}</button> },
            { label: 'Class', render: (c) => <>{c.service}{c.status === 'cancelled' && <span className="badge overdue">Cancelled</span>}</> },
            { label: 'Instructor', hidePhone: true, render: (c) => c.staff_name || '—' },
            { label: 'Room', hidePhone: true, render: (c) => c.room || '—' },
            { label: 'Places', right: true, render: (c) => <span className={sc.num}>{c.taken} / {c.capacity}{Number(c.taken) >= c.capacity && c.status === 'scheduled' ? ' full' : ''}</span> },
            { label: 'Waitlist', right: true, hidePhone: true, render: (c) => <span className={sc.num}>{c.waiting}</span> }
          ]} />
      )}
      {adding && <ClassForm setup={tt.data} onClose={() => setAdding(false)} onDone={() => { setAdding(false); tt.reload(); }} />}
      {open && <Roster cls={open} members={members.data} onClose={() => { setOpen(null); tt.reload(); members.reload(); }} />}
    </div>
  );
}

function ClassForm({ setup, onClose, onDone }: { setup: any; onClose: () => void; onDone: () => void }) {
  const groups = (setup?.services || []).filter((s: any) => s.capacity > 1);
  const [f, setF] = useState<any>({ service_id: groups[0]?.id || '', staff_id: setup?.staff[0]?.user_id || '', date: addDays(today(), 1), time: '07:00', room: '', repeat_weeks: 1 });
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => run(async () => {
    e.preventDefault();
    const starts = new Date(`${f.date}T${f.time}:00`).toISOString();
    const r = await act<any>('scheduler', 'studio_save_class', { p_data: { service_id: f.service_id, staff_id: f.staff_id, starts_at: starts, room: f.room, repeat_weeks: f.repeat_weeks } });
    if (r) { if (r.created === 0) window.alert('Those classes are already on the timetable.'); onDone(); }
  });
  return (
    <Modal title="Add a class" onClose={onClose}>
      <form className="stack" onSubmit={save}>
        {groups.length === 0 && <p className="muted">No group services yet. In Services, give a service more than one place to use it as a class.</p>}
        <Field label="Class type"><select value={f.service_id} onChange={(e) => setF({ ...f, service_id: e.target.value })} required>{groups.map((s: any) => <option key={s.id} value={s.id}>{s.name} ({s.capacity} places)</option>)}</select></Field>
        <Field label="Instructor"><select value={f.staff_id} onChange={(e) => setF({ ...f, staff_id: e.target.value })} required>{(setup?.staff || []).map((s: any) => <option key={s.user_id} value={s.user_id}>{s.name}</option>)}</select></Field>
        <div className="form-grid">
          <Field label="Date"><input type="date" value={f.date} onChange={(e) => setF({ ...f, date: e.target.value })} required /></Field>
          <Field label="Start time"><input type="time" value={f.time} onChange={(e) => setF({ ...f, time: e.target.value })} required /></Field>
        </div>
        <Field label="Room"><input value={f.room} maxLength={120} placeholder="Studio A" onChange={(e) => setF({ ...f, room: e.target.value })} /></Field>
        <Field label="Repeat weekly for (weeks)"><input type="number" min={1} max={26} value={f.repeat_weeks} onChange={(e) => setF({ ...f, repeat_weeks: Number(e.target.value) })} /></Field>
        <div className="actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Adding…' : 'Add to timetable'}</button></div>
      </form>
    </Modal>
  );
}

function Roster({ cls, members, onClose }: { cls: any; members: any; onClose: () => void }) {
  const roster = useRpc<any>('scheduler', 'studio_roster', { p_class: cls.id }, [cls.id]);
  const [contact, setContact] = useState('');
  const { busy, run } = useSubmit();
  const info = roster.data?.class;
  const booked = (roster.data?.bookings || []).filter((b: any) => b.status === 'booked');
  const memberFor = (id: string) => (members?.memberships || []).find((m: any) => m.contact_id === id && m.status === 'active');
  const book = () => run(async () => {
    if (!contact) return;
    const r = await act<any>('scheduler', 'studio_book', { p_class: cls.id, p_contact: contact, p_membership: null });
    if (r) {
      window.alert(r.waitlisted ? `The class is full. Added to the waitlist at number ${r.position}.` : r.credits_left !== null && r.credits_left !== undefined ? `Booked. ${r.credits_left} credits left.` : 'Booked.');
      setContact(''); roster.reload();
    }
  });
  const cancel = (b: any) => run(async () => {
    const late = new Date(info.starts_at).getTime() - Date.now() < info.late_cancel_hours * 3600000;
    if (!(await confirmDialog(late && info.late_cancel_fee > 0 ? `This is inside the ${info.late_cancel_hours}-hour window: the credit is kept and a ${money(info.late_cancel_fee)} late-cancel fee is invoiced. Cancel ${b.name}?` : `Cancel ${b.name}? Any credit goes back and the first person waiting gets the place.`))) return;
    const r = await act<any>('scheduler', 'studio_cancel_booking', { p_booking: b.id, p_reason: null }, 'Cancelled');
    if (r) roster.reload();
  });
  const noShow = (b: any) => run(async () => {
    if (!(await confirmDialog(`Mark ${b.name} as a no-show${info.no_show_fee > 0 ? ` and invoice the ${money(info.no_show_fee)} fee? If they saved a card, it is charged automatically` : ''}?`))) return;
    if (await act('scheduler', 'studio_no_show', { p_booking: b.id }, 'Marked as no-show')) roster.reload();
  });
  const attended = (b: any) => run(async () => {
    const r = await act<any>('scheduler', 'mark_attendance', { p_booking: b.id, p_value: 'attended' }, 'Marked as attended');
    if (r?.forms_missing?.length) toast.info(`${b.name} has not signed ${r.forms_missing.join(', ')}`, { action: { label: 'Sign now', onClick: () => { window.location.href = `/dashboard/scheduler/forms?booking=${b.id}`; } } });
    if (r) roster.reload();
  });
  const tip = (b: any) => run(async () => {
    const amount = window.prompt(`Tip for the instructor from ${b.name}`, '5');
    if (!amount) return;
    if (await act('scheduler', 'booking_add_tip', { p_booking: b.id, p_amount: Number(amount), p_method: 'card' }, 'Tip recorded')) roster.reload();
  });
  const cancelClass = () => run(async () => {
    const reason = window.prompt('Cancel the whole class? Everyone gets their credit back. Reason (shown on their booking):', 'Instructor unwell');
    if (reason === null) return;
    if (await act('scheduler', 'studio_cancel_class', { p_class: cls.id, p_reason: reason }, 'Class cancelled')) onClose();
  });
  return (
    <Modal title={`${cls.service}, ${when(cls.starts_at)}`} onClose={onClose}>
      <div className="stack">
        <ErrorNotice message={roster.error} onRetry={roster.reload} />
        {info && <p className="muted">{cls.staff_name}{info.room ? ` in ${info.room}` : ''}. {booked.length} of {info.capacity} places taken. Late cancel inside {info.late_cancel_hours} hours: {money(info.late_cancel_fee)}. No-show: {money(info.no_show_fee)}.</p>}
        {info && info.status === 'scheduled' && !info.started && (
          <div className={sc.phoneTargets} style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <select aria-label="Member to book" value={contact} onChange={(e) => setContact(e.target.value)}>
              <option value="">Choose a member…</option>
              {(members?.contacts || []).map((c: any) => { const m = memberFor(c.id); return <option key={c.id} value={c.id}>{c.name}{m ? ` · ${m.plan}${m.credits_left !== null ? `, ${m.credits_left} credits` : ''}` : ' · pays per class'}</option>; })}
            </select>
            <button className="primary" disabled={busy || !contact} onClick={book}>{booked.length >= info.capacity ? 'Add to waitlist' : 'Book a place'}</button>
          </div>
        )}
        {!roster.data ? (roster.error ? null : <SkeletonTable rows={3} columns={3} />) : (
          <Table empty="Nobody booked yet" rows={roster.data.bookings} columns={[
            { label: 'Member', render: (b) => <>{b.name}{b.status === 'cancelled' && <span className="badge overdue">Cancelled</span>}{b.attendance === 'no_show' && <span className="badge overdue">No-show</span>}{b.attendance === 'attended' && <span className="badge paid">Attended</span>}</> },
            { label: 'Paid by', hidePhone: true, render: (b) => b.plan ? `${b.plan}${b.credits_left !== null ? ` (${b.credits_left} left)` : ''}` : 'Per class' },
            { label: 'Fees and tips', hidePhone: true, right: true, render: (b) => `${Number(b.fees) ? `fees ${money(b.fees)}` : ''}${Number(b.tips) ? ` tips ${money(b.tips)}` : ''}` || '—' },
            { label: 'Actions', render: (b) => b.status !== 'booked' ? null : (
              <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                {info?.started ? <>
                  {!b.attendance && <button disabled={busy} onClick={() => attended(b)}>Attended</button>}
                  {b.attendance !== 'no_show' && <button disabled={busy} onClick={() => noShow(b)}>No-show</button>}
                  <button disabled={busy} onClick={() => tip(b)}>Add tip</button>
                </> : <button className="danger" disabled={busy} onClick={() => cancel(b)}>Cancel</button>}
              </div>) }
          ]} />
        )}
        {(roster.data?.waitlist || []).length > 0 && (
          <section aria-labelledby="wait-head"><h3 id="wait-head">Waitlist</h3>
            <ol>{roster.data.waitlist.map((w: any) => <li key={w.id}>{w.name} <span className="muted small">added {when(w.added)}</span></li>)}</ol>
            <p className="muted small">When someone cancels in time, the first person here is booked automatically.</p>
          </section>
        )}
        <div className="actions">
          {info?.status === 'scheduled' && !info.started && <button className="danger" disabled={busy} onClick={cancelClass}>Cancel the class</button>}
          <button onClick={onClose}>Close</button>
        </div>
      </div>
    </Modal>
  );
}

// ---------- Memberships ----------
function Members() {
  const data = useRpc<any>('scheduler', 'studio_members');
  const [selling, setSelling] = useState(false);
  const [plan, setPlan] = useState<any>(null);
  const { busy, run } = useSubmit();
  const list: any[] = data.data?.memberships || [];
  const active = list.filter((m) => m.status === 'active');
  const mrr = active.filter((m) => m.kind === 'membership').reduce((n, m) => n + Number(m.price) * (m.period === 'week' ? 52 / 12 : m.period === 'year' ? 1 / 12 : 1), 0);
  const action = (m: any, kind: string) => run(async () => {
    let body: any = {};
    if (kind === 'freeze') {
      const until = window.prompt(`Freeze ${m.member} until (YYYY-MM-DD)? Days frozen are not charged.`, addDays(today(), 14));
      if (!until) return; body = { from: today(), until };
    } else if (kind === 'cancel') {
      const on = window.prompt(`Cancel ${m.member}'s ${m.plan} on (YYYY-MM-DD). Classes can be booked until then.`, m.next_due || today());
      if (!on) return; const reason = window.prompt('Reason', '') || ''; body = { on, reason };
    } else if (kind === 'add_credits') {
      const credits = window.prompt(`Add credits for ${m.member} (use a minus number to take some away)`, '1');
      if (!credits) return; body = { credits: Number(credits), reason: window.prompt('Reason', 'Goodwill credit') || '' };
    }
    if (await act('scheduler', 'studio_membership_action', { p_membership: m.id, p_action: kind, p_data: body }, 'Saved')) data.reload();
  });
  const dues = () => run(async () => {
    if (!(await confirmDialog('Run the dues now? Memberships due today or earlier get a draft invoice and their credits reset; finished freezes, cancellations and expired packs are applied.'))) return;
    const r = await act<any>('scheduler', 'studio_run_dues', { p_date: today() });
    if (r) { window.alert(`${r.renewed} renewed (${money(r.invoiced)} invoiced as drafts), ${r.cancelled} ended, ${r.expired} packs expired, ${r.unfrozen} unfrozen.`); data.reload(); }
  });
  return (
    <div className="stack">
      <ErrorNotice message={data.error} onRetry={data.reload} />
      <div className="stats">
        <Stat label="Active members" value={<span className={sc.num}>{active.length}</span>} />
        <Stat label="Monthly dues" value={<span className={sc.num}>{money(mrr)}</span>} />
        <Stat label="Frozen" value={<span className={sc.num}>{list.filter((m) => m.status === 'frozen').length}</span>} />
        <Stat label="Due today or earlier" value={<span className={sc.num}>{active.filter((m) => m.next_due && m.next_due <= today()).length}</span>} />
      </div>
      {data.data?.can_edit && (
        <div className={sc.phoneTargets} style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
          <button className="primary" onClick={() => setSelling(true)} disabled={!(data.data?.plans || []).some((p: any) => p.active)}><Icon name="plus" size={16} />Sell a membership or pack</button>
          <button onClick={dues} disabled={busy}>Run the dues</button>
          {data.data?.can_manage && <button onClick={() => setPlan({ kind: 'membership', period: 'month', freeze_max_days: 60, active: true })}>New plan</button>}
        </div>
      )}
      {!data.data ? (data.error ? null : <div role="status" aria-label="Loading members"><SkeletonTable rows={4} columns={5} /></div>) : <>
        <Table empty="No members yet" search="Search members" rows={list} columns={[
          { label: 'Member', render: (m) => <><strong>{m.member}</strong><div className="muted small">{m.email}</div></> },
          { label: 'Plan', render: (m) => <>{m.plan}<span className={`badge ${STATUS_BADGE[m.status] || ''}`}>{m.status}</span></> },
          { label: 'Credits left', right: true, render: (m) => <span className={sc.num}>{m.credits_left === null ? 'Unlimited' : `${m.credits_left}${m.plan_credits ? ` of ${m.plan_credits}` : ''}`}</span> },
          { label: 'Next dues', hidePhone: true, render: (m) => m.kind === 'pack' ? (m.expires_on ? `Expires ${formatDate(m.expires_on)}` : '—') : m.subscription_id ? 'Billing subscription' : formatDate(m.next_due) },
          { label: 'Notes', hidePhone: true, render: (m) => [m.status === 'frozen' || (m.frozen_until && m.frozen_until > today()) ? `Frozen ${formatDate(m.frozen_from)} to ${formatDate(m.frozen_until)}` : '', m.cancel_on ? `Ends ${formatDate(m.cancel_on)}` : '', m.last_invoice ? `Last invoice ${m.last_invoice}` : ''].filter(Boolean).join('. ') || '—' },
          { label: 'Actions', render: (m) => !data.data.can_edit || m.status === 'cancelled' || m.status === 'expired' ? null : (
            <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
              {m.status === 'active' && <button disabled={busy} onClick={() => action(m, 'freeze')}>Freeze</button>}
              {m.status === 'frozen' && <button disabled={busy} onClick={() => action(m, 'unfreeze')}>Unfreeze</button>}
              {m.credits_left !== null && <button disabled={busy} onClick={() => action(m, 'add_credits')}>Credits</button>}
              {!m.cancel_on && <button className="danger" disabled={busy} onClick={() => action(m, 'cancel')}>Cancel</button>}
            </div>) }
        ]} />
        <h2>Plans</h2>
        <Table empty="No plans yet. Add a monthly membership or a class pack." rows={data.data.plans} columns={[
          { label: 'Plan', render: (p) => <>{p.name}{!p.active && <span className="badge">Off</span>}</> },
          { label: 'Type', render: (p) => p.kind === 'pack' ? `Pack of ${p.credits}${p.valid_days ? `, valid ${p.valid_days} days` : ''}` : `Every ${p.period}${p.credits ? `, ${p.credits} classes` : ', unlimited'}` },
          { label: 'Price', right: true, render: (p) => money(p.price) },
          { label: 'Freeze up to', hidePhone: true, right: true, render: (p) => `${p.freeze_max_days} days` },
          { label: '', render: (p) => data.data.can_manage ? <button onClick={() => setPlan(p)}>Edit</button> : null }
        ]} />
      </>}
      {selling && <SellForm data={data.data} onClose={() => setSelling(false)} onDone={() => { setSelling(false); data.reload(); }} />}
      {plan && <PlanForm plan={plan} onClose={() => setPlan(null)} onDone={() => { setPlan(null); data.reload(); }} />}
    </div>
  );
}

function SellForm({ data, onClose, onDone }: { data: any; onClose: () => void; onDone: () => void }) {
  const plans = (data?.plans || []).filter((p: any) => p.active);
  const [f, setF] = useState<any>({ plan_id: plans[0]?.id || '', contact_id: '', started_on: today(), subscription_id: '', notes: '' });
  const { busy, run } = useSubmit();
  const chosen = plans.find((p: any) => p.id === f.plan_id);
  const save = (e: FormEvent) => run(async () => {
    e.preventDefault();
    const r = await act<any>('scheduler', 'studio_start_membership', { p_data: f }, f.subscription_id ? 'Membership started' : 'Membership started and first invoice drafted');
    if (r) onDone();
  });
  return (
    <Modal title="Sell a membership or pack" onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <Field label="Member"><select value={f.contact_id} onChange={(e) => setF({ ...f, contact_id: e.target.value })} required><option value="">Choose a contact…</option>{(data?.contacts || []).map((c: any) => <option key={c.id} value={c.id}>{c.name}{c.email ? ` (${c.email})` : ''}</option>)}</select></Field>
        <Field label="Plan"><select value={f.plan_id} onChange={(e) => setF({ ...f, plan_id: e.target.value })} required>{plans.map((p: any) => <option key={p.id} value={p.id}>{p.name}, {money(p.price)}</option>)}</select></Field>
        <Field label="Starts on"><input type="date" value={f.started_on} onChange={(e) => setF({ ...f, started_on: e.target.value })} required /></Field>
        {chosen?.kind === 'membership' && <Field label="Billing subscription ID (optional, if Subscriptions collects the dues)"><input value={f.subscription_id} onChange={(e) => setF({ ...f, subscription_id: e.target.value.trim() })} placeholder="Leave empty to invoice dues from here" /></Field>}
        <Field label="Notes"><textarea value={f.notes} maxLength={2000} onChange={(e) => setF({ ...f, notes: e.target.value })} placeholder="Injuries, goals, corporate rate…" /></Field>
        <div className="actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Start membership'}</button></div>
      </form>
    </Modal>
  );
}

function PlanForm({ plan, onClose, onDone }: { plan: any; onClose: () => void; onDone: () => void }) {
  const [f, setF] = useState<any>({ ...plan, credits: plan.credits ?? '', valid_days: plan.valid_days ?? '' });
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('scheduler', 'studio_save_plan', { p_data: f }, 'Plan saved')) onDone();
  });
  return (
    <Modal title={plan.id ? `Edit ${plan.name}` : 'New plan'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <Field label="Name"><input value={f.name || ''} maxLength={120} onChange={(e) => setF({ ...f, name: e.target.value })} required placeholder="Unlimited Monthly" /></Field>
        <Field label="Type"><select value={f.kind} onChange={(e) => setF({ ...f, kind: e.target.value })}><option value="membership">Recurring membership</option><option value="pack">Class pack (one payment)</option></select></Field>
        <div className="form-grid">
          <Field label="Price"><input type="number" min={0} step="0.01" value={f.price ?? ''} onChange={(e) => setF({ ...f, price: e.target.value })} required /></Field>
          {f.kind === 'membership' && <Field label="Every"><select value={f.period} onChange={(e) => setF({ ...f, period: e.target.value })}><option value="week">Week</option><option value="month">Month</option><option value="year">Year</option></select></Field>}
          <Field label={f.kind === 'pack' ? 'Classes in the pack' : 'Classes per period (empty = unlimited)'}><input type="number" min={1} max={1000} value={f.credits} onChange={(e) => setF({ ...f, credits: e.target.value })} required={f.kind === 'pack'} /></Field>
          {f.kind === 'pack' && <Field label="Valid for (days)"><input type="number" min={1} max={1095} value={f.valid_days} onChange={(e) => setF({ ...f, valid_days: e.target.value })} /></Field>}
          <Field label="Freeze allowed (days)"><input type="number" min={0} max={365} value={f.freeze_max_days} onChange={(e) => setF({ ...f, freeze_max_days: e.target.value })} /></Field>
        </div>
        <label><input type="checkbox" checked={f.active !== false} onChange={(e) => setF({ ...f, active: e.target.checked })} /> On sale</label>
        <div className="actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save plan'}</button></div>
      </form>
    </Modal>
  );
}

// ---------- Commission and tips ----------
// ---------- Fees and saved cards ----------
function Fees() {
  const data = useRpc<any[]>('scheduler', 'fee_charges', {}, []);
  const rows: any[] = data.data || [];
  const [busy, setBusy] = useState('');
  const retry = async (fee: any) => {
    setBusy(fee.fee_id);
    if (await act('scheduler', 'retry_fee_charge', { p_fee: fee.fee_id }, 'Charging the saved card again')) setTimeout(data.reload, 4000);
    setBusy('');
  };
  const copy = async (token: string) => {
    try {
      await navigator.clipboard.writeText(`${window.location.origin}/pay/${token}`);
      toast.success('Pay link copied', { detail: 'Send it to the customer.' });
    } catch {
      toast.info(`${window.location.origin}/pay/${token}`);
    }
  };
  const sum = (status: string) => rows.filter((r) => r.status === status).reduce((n, r) => n + Number(r.amount), 0);
  return (
    <div className="stack">
      <p className="muted">
        Customers can save a card when they book a service with a no-show or late-cancel fee (on your public booking page and their booking link).
        It needs Stripe connected in Shop settings. When you mark a no-show, or someone cancels late, the fee is charged to the saved card straight away
        and paid into Accounting. If the card&apos;s bank asks the customer to confirm, or declines, send them the pay link.
      </p>
      <div className="stats">
        <Stat label="Charged to cards" value={<span className={sc.num}>{money(sum('charged'))}</span>} />
        <Stat label="Waiting for the customer" value={<span className={sc.num}>{money(sum('needs_customer') + sum('failed'))}</span>} />
        <Stat label="No saved card" value={<span className={sc.num}>{money(sum('none'))}</span>} />
      </div>
      <ErrorNotice message={data.error} onRetry={data.reload} />
      {!data.data ? (data.error ? null : <SkeletonTable rows={4} columns={5} />) : (
        <Table empty="No no-show or late cancellation fees in the last 90 days" search="Search fees" rows={rows} columns={[
          { label: 'Booking', render: (f) => <>{f.customer}<div className="muted small">{when(f.when)}</div></> },
          { label: 'Fee', render: (f) => (f.kind === 'no_show' ? 'No-show' : 'Late cancellation') },
          { label: 'Amount', right: true, render: (f) => money(f.amount) },
          { label: 'Card', hidePhone: true, render: (f) => f.card || '—' },
          { label: 'Status', render: (f) => <><span className={`badge ${CHARGE[f.status]?.[1] || 'draft'}`}>{CHARGE[f.status]?.[0] || f.status}</span>
            {f.detail && <div className="muted small">{f.detail}</div>}</> },
          { label: '', right: true, render: (f) => (
            <div className="row-actions">
              {['needs_customer', 'failed', 'none'].includes(f.status) && f.card && <button className="small" disabled={busy === f.fee_id} onClick={() => retry(f)}>Charge again</button>}
              {f.pay_token && f.status !== 'charged' && <button className="small" onClick={() => copy(f.pay_token)}>Copy pay link</button>}
            </div>
          ) }
        ]} />
      )}
    </div>
  );
}

function Earnings() {
  const start = `${today().slice(0, 8)}01`;
  const [range, setRange] = useState({ from: start, to: today() });
  const data = useRpc<any>('scheduler', 'studio_staff_earnings', { p_from: range.from, p_to: range.to }, [range.from, range.to]);
  const staff: any[] = data.data?.staff || [];
  return (
    <div className="stack">
      <p className="muted">Each appointment earns its instructor the commission rate set in HR (Commission rules), and tips go to them in full. The same lines appear in HR commission statements.</p>
      <div className={sc.phoneTargets} style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
        <Field label="From"><input type="date" value={range.from} onChange={(e) => setRange({ ...range, from: e.target.value })} /></Field>
        <Field label="To"><input type="date" value={range.to} onChange={(e) => setRange({ ...range, to: e.target.value })} /></Field>
      </div>
      <ErrorNotice message={data.error} onRetry={data.reload} />
      {data.data && (data.data.rules || []).length === 0 && <section className={sc.attention}><h2><Icon name="warn" size={16} />No commission rate set</h2><ul><li>Add a rule for services in HR, Commissions, so appointments earn commission.</li></ul></section>}
      <div className="stats">
        <Stat label="Appointments" value={<span className={sc.num}>{staff.reduce((n, x) => n + Number(x.appointments), 0)}</span>} />
        <Stat label="Service sales" value={<span className={sc.num}>{money(staff.reduce((n, x) => n + Number(x.service_sales), 0))}</span>} />
        <Stat label="Commission" value={<span className={sc.num}>{money(staff.reduce((n, x) => n + Number(x.commission), 0))}</span>} />
        <Stat label="Tips" value={<span className={sc.num}>{money(staff.reduce((n, x) => n + Number(x.tips), 0))}</span>} />
      </div>
      {!data.data ? (data.error ? null : <SkeletonTable rows={3} columns={5} />) : <>
        <Table empty="No appointments in these dates" rows={staff} columns={[
          { label: 'Instructor', render: (x) => x.name },
          { label: 'Appointments', right: true, render: (x) => x.appointments },
          { label: 'Sales', right: true, hidePhone: true, render: (x) => money(x.service_sales) },
          { label: 'Commission', right: true, render: (x) => money(x.commission) },
          { label: 'Tips', right: true, render: (x) => money(x.tips) },
          { label: 'Total owed', right: true, render: (x) => <strong>{money(x.total)}</strong> }
        ]} />
        <h2>Lines</h2>
        <Table empty="No lines" search="Search lines" rows={data.data.lines} columns={[
          { label: 'Date', render: (l) => formatDate(l.happened_on) },
          { label: 'Instructor', hidePhone: true, render: (l) => l.staff_name || '—' },
          { label: 'What', render: (l) => `${l.source}: ${l.item}` },
          { label: 'Amount', right: true, render: (l) => money(l.sale) },
          { label: 'Rate', right: true, hidePhone: true, render: (l) => l.rate_pct === null ? '—' : `${l.rate_pct}%` },
          { label: 'Earned', right: true, render: (l) => money(l.commission) }
        ]} />
      </>}
    </div>
  );
}

// ---------- Class rules ----------
function Rules() {
  const tt = useRpc<any>('scheduler', 'studio_timetable', { p_from: today(), p_days: 1 });
  const [edit, setEdit] = useState<any>(null);
  return (
    <div className="stack">
      <p className="muted">Rules for each service. Give a service more than one place to run it as a class. Late cancellations inside the window keep the credit and invoice the fee; no-shows invoice the no-show fee. A deposit is invoiced when someone books on the public booking page, with a pay link when card payments are set up in Accounting.</p>
      <ErrorNotice message={tt.error} onRetry={tt.reload} />
      {!tt.data ? (tt.error ? null : <SkeletonTable rows={3} columns={5} />) : tt.data.services.length === 0
        ? <EmptyState icon="scheduler" title="No services yet" line="Add a service in Services first." action={{ label: 'Open Services', href: '/dashboard/scheduler/services' }} />
        : <Table empty="" rows={tt.data.services} columns={[
          { label: 'Class', render: (s) => s.name },
          { label: 'Places', right: true, render: (s) => s.capacity },
          { label: 'Late cancel', render: (s) => `${s.late_cancel_hours} h, ${money(s.late_cancel_fee)}` },
          { label: 'No-show', right: true, render: (s) => money(s.no_show_fee) },
          { label: 'Credits', right: true, hidePhone: true, render: (s) => s.credits_per_booking },
          { label: 'Deposit', right: true, hidePhone: true, render: (s) => `${Number(s.deposit_pct)}%` },
          { label: '', render: (s) => tt.data.can_edit ? <button onClick={() => setEdit(s)}>Edit</button> : null }
        ]} />}
      {edit && <RulesForm svc={edit} onClose={() => setEdit(null)} onDone={() => { setEdit(null); tt.reload(); }} />}
    </div>
  );
}

function RulesForm({ svc, onClose, onDone }: { svc: any; onClose: () => void; onDone: () => void }) {
  const [f, setF] = useState<any>({ capacity: svc.capacity, late_cancel_hours: svc.late_cancel_hours, late_cancel_fee: svc.late_cancel_fee, no_show_fee: svc.no_show_fee, credits_per_booking: svc.credits_per_booking, deposit_pct: svc.deposit_pct });
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('scheduler', 'studio_save_rules', { p_service: svc.id, p_data: f }, 'Rules saved')) onDone();
  });
  const num = (k: string, label: string, props: any = {}) => <Field label={label}><input type="number" value={f[k]} onChange={(e) => setF({ ...f, [k]: e.target.value })} {...props} /></Field>;
  return (
    <Modal title={`Rules for ${svc.name}`} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <div className="form-grid">
          {num('capacity', 'Places per session', { min: 1, max: 500 })}
          {num('credits_per_booking', 'Credits used per booking', { min: 0, max: 50 })}
          {num('late_cancel_hours', 'Late-cancel window (hours before)', { min: 0, max: 336 })}
          {num('late_cancel_fee', 'Late-cancel fee', { min: 0, step: '0.01' })}
          {num('no_show_fee', 'No-show fee', { min: 0, step: '0.01' })}
          {num('deposit_pct', 'Online booking deposit (%)', { min: 0, max: 100, step: '0.01' })}
        </div>
        <div className="actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save rules'}</button></div>
      </form>
    </Modal>
  );
}
