import Link from 'next/link';
import { ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Pill, Stat, day, todayIso, num } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Benefits: one home for plans, yearly enrolment and life events. Plans, enrolment windows and choices already live on
// /dashboard/compensation/benefits, /dashboard/compensation/enrolment and /dashboard/hr/my-benefits; this page links
// to them and adds life events (marriage, new child, move...). HR approval opens a 30-day change window for that person.
// Approved choices flow into payroll through the existing benefit deduction hook. Server side: migration 7060.
export default function Benefits() {
  return <AppShell><BenefitsApp /></AppShell>;
}

const KIND: Record<string, string> = {
  marriage: 'Marriage or partnership', new_child: 'New child', move: 'Moved home', divorce: 'Divorce or separation', death: 'Death in the family', other: 'Other'
};
const STATUS: Record<string, { label: string; tone: 'good' | 'warn' | 'bad' | 'muted' }> = {
  pending: { label: 'Waiting for HR', tone: 'warn' }, approved: { label: 'Approved', tone: 'good' },
  rejected: { label: 'Not approved', tone: 'bad' }, withdrawn: { label: 'Withdrawn', tone: 'muted' }
};
const TIER: Record<string, string> = {
  employee: 'Just me', employee_spouse: 'Me + spouse or partner', employee_children: 'Me + children', family: 'Family', none: 'Drop this plan'
};

type Event = { id: string; kind: string; event_date: string; note: string | null; status: string; change_until: string | null; decision_note: string | null };
type AdminEvent = Event & { employee: string; changes: number };
type Tier = { tier: string; employee_cost: number; employer_cost: number };
type Plan = { plan_id: string; plan: string; kind: string; max_dependants: number | null; current: string | null; pending: boolean; tiers: Tier[] };
type Mine = { employee: boolean; events?: Event[]; open?: { id: string; kind: string; change_until: string } | null; plans?: Plan[] };
type Dep = { id: string; name: string; relationship: string };

function Page({ children }: { children: ReactNode }) {
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div><h1>Benefits</h1><p className="muted">Plans, yearly enrolment and life events. A life event approved by HR lets someone change their plans for 30 days.</p></div>
      </div>
      <div className="card">
        <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
          <Link href="/dashboard/hr/my-benefits">My benefits and yearly enrolment</Link>
          <Link href="/dashboard/compensation/benefits">Benefit plans</Link>
          <Link href="/dashboard/compensation/enrolment">Enrolment windows and approvals</Link>
          <Link href="/dashboard/hr/benefits-checks">Benefits checks</Link>
        </div>
      </div>
      {children}
    </div>
  );
}

function BenefitsApp() {
  const account = useAccount();
  const isHr = !!account?.isManager;
  const [mine, setMine] = useState<Mine | null>(null);
  const [deps, setDeps] = useState<Dep[]>([]);
  const [queue, setQueue] = useState<AdminEvent[]>([]);
  const [error, setError] = useState('');
  const [report, setReport] = useState<{ kind: string; event_date: string; note: string } | null>(null);
  const [change, setChange] = useState<{ plan: Plan; tier: string; deps: string[] } | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const [m, b] = await Promise.all([rpc<Mine>('comp', 'my_life_events'), rpc<{ dependants?: Dep[] }>('comp', 'my_benefits')]);
      setMine(m); setDeps(b.dependants || []);
      if (isHr) setQueue(await rpc<AdminEvent[]>('comp', 'life_events_admin'));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [isHr]);
  useEffect(() => { load(); }, [load]);

  const act = (fn: () => Promise<unknown>, done: string) => run(async () => {
    try { await fn(); toast.success(done); await load(); return true; }
    catch (err: any) { toast.error('That did not go through', { detail: err.message }); return false; }
  });

  if (!mine) return <Page>{error ? <ErrorNotice message={error} onRetry={load} /> : <><SkeletonStats count={3} /><SkeletonTable rows={5} /></>}</Page>;

  const events = mine.events || [];
  const plans = mine.plans || [];
  const waiting = queue.filter((e) => e.status === 'pending');

  const submitReport = async () => {
    if (!report) return;
    const ok = await act(() => rpc('comp', 'life_event_report', { p_kind: report.kind, p_event_date: report.event_date, p_note: report.note || null }), 'Sent to HR');
    if (ok) setReport(null);
  };
  const submitChange = async () => {
    if (!change) return;
    const ok = await act(() => rpc('comp', 'life_event_enrol', {
      p_plan: change.plan.plan_id, p_tier: change.tier, p_dependants: change.tier === 'employee' || change.tier === 'none' ? [] : change.deps
    }), 'Change sent to HR');
    if (ok) setChange(null);
  };

  return (
    <Page>
      <div className="stats">
        <Stat label="Change window" value={mine.open ? `Until ${day(mine.open.change_until)}` : 'Closed'} tone={mine.open ? 'good' : undefined} />
        <Stat label="My life events" value={events.length} />
        {isHr && <Stat label="Waiting for HR" value={waiting.length} tone={waiting.length ? 'warn' : 'good'} />}
      </div>

      {mine.employee && (
        <div className="card">
          <div className="page-head" style={{ marginBottom: 8 }}>
            <div><h2>My life events</h2><p className="muted small">Tell HR about a marriage, a new child, a move or another change. Report it within 60 days.</p></div>
            <button disabled={busy} onClick={() => setReport({ kind: 'marriage', event_date: todayIso(), note: '' })}>Report a life event</button>
          </div>
          {events.length === 0 ? <EmptyState compact icon="leave" title="No life events yet" line="When something changes at home, report it here so you can change your plans." /> : (
            <table>
              <thead><tr><th>What happened</th><th>Date</th><th>Status</th><th>Change plans until</th><th /></tr></thead>
              <tbody>{events.map((e) => (
                <tr key={e.id}>
                  <td>{KIND[e.kind] || e.kind}{e.decision_note && <div className="muted small">HR: {e.decision_note}</div>}</td>
                  <td>{day(e.event_date)}</td>
                  <td><Pill tone={STATUS[e.status]?.tone || 'muted'}>{STATUS[e.status]?.label || e.status}</Pill></td>
                  <td>{e.change_until ? day(e.change_until) : '-'}</td>
                  <td>{e.status === 'pending' && <button className="secondary" disabled={busy} onClick={() => act(() => rpc('comp', 'life_event_withdraw', { p_event: e.id }), 'Withdrawn')}>Withdraw</button>}</td>
                </tr>))}
              </tbody>
            </table>
          )}
        </div>
      )}

      {mine.open && (
        <div className="card">
          <h2>Change my plans</h2>
          <p className="muted small">Your change window is open until {day(mine.open.change_until)}. Each change goes to HR to approve, then payroll uses the new cost.</p>
          {plans.length === 0 ? <EmptyState compact icon="leave" title="No plans you can join" line="HR has not set up a plan you qualify for." /> : (
            <table>
              <thead><tr><th>Plan</th><th>You have now</th><th /></tr></thead>
              <tbody>{plans.map((p) => (
                <tr key={p.plan_id}>
                  <td>{p.plan}<div className="muted small">{p.kind}</div></td>
                  <td>{p.current ? TIER[p.current] || p.current : 'Not on this plan'}{p.pending && <> <Pill tone="warn">Change waiting for HR</Pill></>}</td>
                  <td><button disabled={busy} onClick={() => setChange({ plan: p, tier: p.tiers[0]?.tier || 'employee', deps: [] })}>Change</button></td>
                </tr>))}
              </tbody>
            </table>
          )}
        </div>
      )}

      {isHr && (
        <div className="card">
          <h2>Life events to review</h2>
          {queue.length === 0 ? <EmptyState compact icon="check" title="No life events yet" line="Staff report life events from this page." /> : (
            <table>
              <thead><tr><th>Person</th><th>What happened</th><th>Date</th><th>Status</th><th>Changes</th><th /></tr></thead>
              <tbody>{queue.map((e) => (
                <tr key={e.id}>
                  <td>{e.employee}</td>
                  <td>{KIND[e.kind] || e.kind}{e.note && <div className="muted small">{e.note}</div>}</td>
                  <td>{day(e.event_date)}</td>
                  <td><Pill tone={STATUS[e.status]?.tone || 'muted'}>{STATUS[e.status]?.label || e.status}</Pill>{e.change_until && <div className="muted small">until {day(e.change_until)}</div>}</td>
                  <td>{num(e.changes)}{e.changes > 0 && <div className="small"><Link href="/dashboard/compensation/enrolment">Approve changes</Link></div>}</td>
                  <td>{e.status === 'pending' && (
                    <span style={{ display: 'flex', gap: 8 }}>
                      <button disabled={busy} onClick={() => act(() => rpc('comp', 'life_event_decide', { p_event: e.id, p_approve: true }), 'Approved. 30-day change window open.')}>Approve</button>
                      <button className="secondary" disabled={busy} onClick={() => act(() => rpc('comp', 'life_event_decide', { p_event: e.id, p_approve: false }), 'Not approved')}>Reject</button>
                    </span>)}</td>
                </tr>))}
              </tbody>
            </table>
          )}
        </div>
      )}

      {report && (
        <Modal title="Report a life event" onClose={() => setReport(null)}>
          <div className="stack">
            <label>What happened
              <select value={report.kind} onChange={(e) => setReport({ ...report, kind: e.target.value })}>
                {Object.entries(KIND).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </label>
            <label>Date it happened<input type="date" value={report.event_date} onChange={(e) => setReport({ ...report, event_date: e.target.value })} /></label>
            <label>Note for HR (optional)<textarea maxLength={500} value={report.note} onChange={(e) => setReport({ ...report, note: e.target.value })} /></label>
            <div style={{ display: 'flex', gap: 8 }}>
              <button disabled={busy || !report.event_date} onClick={submitReport}>Send to HR</button>
              <button className="secondary" onClick={() => setReport(null)}>Cancel</button>
            </div>
          </div>
        </Modal>
      )}

      {change && (
        <Modal title={`Change ${change.plan.plan}`} onClose={() => setChange(null)}>
          <div className="stack">
            <label>Cover
              <select value={change.tier} onChange={(e) => setChange({ ...change, tier: e.target.value })}>
                {change.plan.tiers.map((t) => <option key={t.tier} value={t.tier}>{TIER[t.tier] || t.tier} (you pay {num(t.employee_cost)} a month)</option>)}
                {change.plan.current && <option value="none">{TIER.none}</option>}
              </select>
            </label>
            {change.tier !== 'employee' && change.tier !== 'none' && (
              deps.length === 0 ? <p className="muted small">Add your dependants on <Link href="/dashboard/hr/my-benefits">My benefits</Link> first.</p> : (
                <div><div className="small">Who is covered with you</div>
                  {deps.map((d) => (
                    <label key={d.id} style={{ display: 'block' }}>
                      <input type="checkbox" checked={change.deps.includes(d.id)}
                        onChange={(e) => setChange({ ...change, deps: e.target.checked ? [...change.deps, d.id] : change.deps.filter((x) => x !== d.id) })} /> {d.name} ({d.relationship})
                    </label>))}
                </div>)
            )}
            <div style={{ display: 'flex', gap: 8 }}>
              <button disabled={busy} onClick={submitChange}>Send to HR</button>
              <button className="secondary" onClick={() => setChange(null)}>Cancel</button>
            </div>
          </div>
        </Modal>
      )}
    </Page>
  );
}
