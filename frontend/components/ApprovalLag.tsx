import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// Approval bottlenecks (migration 6290): where approvals wait longest, by type and by approver, and what has been stuck over 7 days.
// Owners and admins only; for anyone else, or before 6290 is applied, nothing is drawn.

type Kind = { kind: string; decided: number; median_hours: number | null; worst_hours: number | null; pending: number; stuck: number };
type Person = { user_id: string; name: string | null; decided: number; median_hours: number | null; worst_hours: number | null; pending: number; stuck: number };
type Stuck = { kind: string; label: string; ref: string; days_waiting: number; amount: number | null; currency: string | null; approver: string | null; submitted_by: string | null };
type Lag = {
  stuck_days: number; pending: number; stuck_count: number; decided_90d: number; direction: 'slower' | 'faster' | 'steady' | 'unclear';
  sentence: string; by_type: Kind[]; by_approver: Person[]; stuck: Stuck[];
};

export const span = (h: number | null | undefined) => {
  if (h == null) return 'none yet';
  if (h >= 48) return `${Math.round(h / 24)} days`;
  if (h >= 24) return '1 day';
  if (h >= 1.5) return `${Math.round(h)} hours`;
  if (h >= 1) return '1 hour';
  return `${Math.max(Math.round(h * 60), 1)} minutes`;
};

export default function ApprovalLag({ tenant }: { tenant: string }) {
  const [d, setD] = useState<Lag | null>(null);

  useEffect(() => {
    let live = true;
    setD(null);
    rpc<Lag>('analytics', 'approval_lag').then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, [tenant]);

  if (!d || (d.pending === 0 && d.decided_90d === 0)) return null;
  const late = d.stuck_count > 0;
  const people = d.by_approver.filter((p) => p.decided > 0).slice(0, 4);

  return (
    <section className="card stack" id="approval-lag" aria-label="Approval bottlenecks">
      <span><NewTag /><span className="muted">Approval bottlenecks</span></span>
      <strong style={{ fontSize: 28, color: late ? 'var(--danger, #b42318)' : undefined }}>
        {late ? `${d.stuck_count} stuck over ${d.stuck_days} days` : 'Nothing stuck'}
      </strong>
      <p style={{ margin: 0 }}>{d.sentence}</p>
      {!!d.by_type.length && (
        <div className="stack" style={{ gap: 2 }}>
          {d.by_type.slice(0, 5).map((k) => (
            <p key={k.kind} className="muted" style={{ margin: 0 }}>
              {k.kind}: {k.decided ? `typical wait ${span(k.median_hours)}, worst ${span(k.worst_hours)}` : 'no decisions yet'}
              {k.pending ? ` · ${k.pending} waiting${k.stuck ? ` (${k.stuck} stuck)` : ''}` : ''}
            </p>
          ))}
        </div>
      )}
      {!!people.length && (
        <p className="muted" style={{ margin: 0 }}>
          Slowest approvers: {people.map((p) => `${p.name || 'Unknown'} ${span(p.median_hours)} (${p.decided})`).join(', ')}
        </p>
      )}
      {!!d.stuck.length && (
        <ul style={{ margin: 0, paddingLeft: 18 }}>
          {d.stuck.slice(0, 5).map((s) => (
            <li key={`${s.kind}${s.ref}`}>
              {s.kind}: {s.label} · {Math.round(s.days_waiting)} days
              {s.approver ? ` · with ${s.approver}` : s.submitted_by ? ` · from ${s.submitted_by}` : ''}
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}
