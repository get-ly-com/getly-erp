import { useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/field.module.css';

export default function FieldPlanDay() {
  return <AppShell><PlanDayApp /></AppShell>;
}

const tomorrow = () => {
  const d = new Date();
  d.setDate(d.getDate() + 1);
  return d.toISOString().slice(0, 10);
};

// "Plan my day": books every waiting job for a day in one go (field.dispatch_propose).
// Uses skills, certificates, shifts, time off, distance and urgency. Nothing is booked until you accept.
function PlanDayApp() {
  const [date, setDate] = useState(tomorrow());
  const [plan, setPlan] = useState<any>(null);
  const [picked, setPicked] = useState<Set<string>>(new Set());
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const show = (p: any) => {
    setPlan(p);
    setPicked(new Set((p?.assignments || []).map((a: any) => a.job_id)));
  };
  useEffect(() => {
    rpc('field', 'dispatch_proposal', { p_id: null })
      .then((p: any) => { if (p?.status === 'proposed') { setDate(p.plan_date); show(p); } })
      .catch((err: any) => setError(err.message));
  }, []);

  const byTech = useMemo(() => {
    const groups = new Map<string, any[]>();
    (plan?.assignments || []).forEach((a: any) => groups.set(a.technician, [...(groups.get(a.technician) || []), a]));
    return Array.from(groups.entries()).map(([name, list]) => [name, [...list].sort((x, y) => x.time.localeCompare(y.time))] as [string, any[]]);
  }, [plan]);

  const propose = () => run(async () => {
    try {
      show(await rpc('field', 'dispatch_propose', { p_date: date, p_settings: null }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  });
  const accept = (jobs: string[] | null) => run(async () => {
    try {
      const res = await rpc('field', 'dispatch_accept', { p_id: plan.id, p_jobs: jobs });
      const skipped = res.skipped?.length || 0;
      toast.success(`${res.booked} job${res.booked === 1 ? '' : 's'} booked`, skipped ? { detail: `${skipped} skipped: ${res.skipped[0].reason}` } : undefined);
      show(res.proposal);
    } catch (err: any) {
      setError(err.message);
    }
  });
  const discard = () => run(async () => {
    try {
      await rpc('field', 'dispatch_discard', { p_id: plan.id });
      setPlan(null);
      toast.success('Plan discarded');
    } catch (err: any) {
      setError(err.message);
    }
  });
  const toggle = (id: string) => setPicked((current) => {
    const next = new Set(current);
    if (next.has(id)) next.delete(id); else next.add(id);
    return next;
  });

  const open = plan?.status === 'proposed';
  const assigned = plan?.assignments?.length || 0;

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Plan my day</h1>
          <p className="muted">Books every waiting job for a day: right skills and certificates, on shift, nearest first. Check it, then accept.</p>
        </div>
        <div style={{ display: 'flex', gap: 8, alignItems: 'end' }}>
          <label>Day<input type="date" value={date} onChange={(e) => setDate(e.target.value)} /></label>
          <button className="primary" onClick={propose} disabled={busy || !date} aria-busy={busy}>{busy ? 'Planning…' : 'Plan the day'}</button>
        </div>
      </div>

      <ErrorNotice message={error} />

      {!plan ? (
        <div className="card"><EmptyState icon="calendar" title="No plan yet" line="Pick a day and press Plan the day. Nothing is booked until you accept." /></div>
      ) : (
        <>
          <div className={s.tiles}>
            <Stat label="Planned" value={<span className={s.num}>{assigned}</span>} note={formatDate(plan.plan_date)} tone="good" />
            <Stat label="Could not place" value={<span className={s.num}>{plan.unassigned?.length || 0}</span>} note="See the reasons below" tone={plan.unassigned?.length ? 'warn' : undefined} />
            <Stat label="Driving" value={<span className={s.num}>{plan.total_km ?? 0} km</span>} note="Where addresses are on the map" />
          </div>

          {!open && <p className="muted">This plan was {plan.status}{plan.result?.booked ? `: ${plan.result.booked.length} booked` : ''}.</p>}

          {byTech.map(([name, list]) => (
            <section key={name} className="card table-wrap" aria-label={`Plan for ${name}`}>
              <h2 style={{ margin: '0 0 8px', fontSize: 'var(--text-lg)' }}>{name} <span className="muted" style={{ fontSize: 'var(--text-sm)' }}>{list.length} job{list.length === 1 ? '' : 's'}</span></h2>
              <table>
                <thead><tr>{open && <th><span className="sr-only">Pick</span></th>}<th>Time</th><th>Job</th><th className={s.hidePhone}>Where</th><th>Notes</th></tr></thead>
                <tbody>
                  {list.map((a: any) => (
                    <tr key={a.job_id}>
                      {open && <td><input type="checkbox" checked={picked.has(a.job_id)} onChange={() => toggle(a.job_id)} aria-label={`Book ${a.number}`} /></td>}
                      <td>{a.time}–{a.end_time}</td>
                      <td><strong>{a.number}</strong> {a.title}<div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{a.customer_name}</div></td>
                      <td className={s.hidePhone}>{a.site_address || <span className="muted">—</span>}</td>
                      <td>
                        {a.km != null && <span className="muted">{Number(a.km).toFixed(1)} km </span>}
                        {a.late_minutes > 0 && <span className="badge overdue">{a.late_minutes} min late</span>}
                        {a.overtime_minutes > 0 && <span className="badge waiting">{a.overtime_minutes} min overtime</span>}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </section>
          ))}

          {plan.unassigned?.length > 0 && (
            <section className="card table-wrap" aria-labelledby="left-head">
              <h2 id="left-head" style={{ margin: '0 0 8px', fontSize: 'var(--text-lg)' }}>Could not place</h2>
              <table>
                <thead><tr><th>Job</th><th>Why</th></tr></thead>
                <tbody>
                  {plan.unassigned.map((u: any) => (
                    <tr key={u.job_id}><td><strong>{u.number}</strong> {u.title}</td><td>{u.reason}</td></tr>
                  ))}
                </tbody>
              </table>
            </section>
          )}

          {open && assigned > 0 && (
            <div className="form-actions">
              <button className="primary" disabled={busy} onClick={() => accept(null)}>Book all {assigned}</button>
              <button disabled={busy || picked.size === 0 || picked.size === assigned} onClick={() => accept(Array.from(picked))}>Book {picked.size} picked</button>
              <button className="ghost" disabled={busy} onClick={discard}>Discard</button>
            </div>
          )}
        </>
      )}
    </div>
  );
}
