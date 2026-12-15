import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// After-Hours Activity Watch (migration 6580): voids, refunds, manual discounts and manual postings made outside opening hours
// or on days off, by person. Owners, admins and accountants only; for anyone else, or before 6580 is applied, nothing is drawn.

type Person = {
  user_id: string; name: string; outside: number; total: number; share_pct: number; nights: number; days_off: number;
  voids: number; refunds: number; discounts: number; postings: number; amount: number; last_at: string | null; severity: 'look' | 'urgent';
};
type Recent = { kind: 'void' | 'refund' | 'discount' | 'posting'; ref: string | null; amount: number; local_at: string; class: 'night' | 'day_off'; name: string };
type Watch = {
  currency: string; days: number; time_zone: string; hours_basis: 'staff schedule' | 'default hours'; sentence: string;
  total_actions: number; outside_actions: number; flagged: number; urgent: number; people: Person[]; recent: Recent[];
};

const KIND: Record<Recent['kind'], string> = { void: 'Voided invoice', refund: 'Refund', discount: 'Manual discount', posting: 'Manual journal' };

const when = (iso: string) => new Date(iso).toLocaleString(undefined, { weekday: 'short', day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });

export default function AfterHoursWatch({ tenant }: { tenant?: string }) {
  const [w, setW] = useState<Watch | null>(null);

  useEffect(() => {
    let live = true;
    setW(null);
    rpc<Watch>('analytics', 'after_hours_watch', { p_days: 30 }).then((d) => live && setW(d)).catch(() => live && setW(null));
    return () => { live = false; };
  }, [tenant]);

  if (!w || w.total_actions === 0) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, w.currency);
  const basis = w.hours_basis === 'staff schedule'
    ? 'Opening hours come from your staff schedule (an hour of grace either side)'
    : 'No staff schedule is set, so opening hours are 07:00 to 21:00 on weekdays (an hour of grace either side)';

  return (
    <div className="card stack" id="after-hours" aria-label="After-hours activity">
      <h2><NewTag />After-hours activity</h2>
      <p style={{ margin: 0 }}>{w.sentence}</p>
      {!!w.people.length && (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Person</th><th>Outside hours</th><th>Nights</th><th>Days off</th><th>Voids</th><th>Refunds</th><th>Discounts</th><th>Postings</th><th>Amount</th></tr></thead>
            <tbody>
              {w.people.map((p) => (
                <tr key={p.user_id}>
                  <td className="wrap">
                    {p.name}{' '}
                    <span className="muted" style={{ color: p.severity === 'urgent' ? 'var(--danger, #b42318)' : undefined }}>
                      {p.severity === 'urgent' ? 'Urgent' : 'Look at this'}
                    </span>
                  </td>
                  <td>{p.outside} of {p.total} ({p.share_pct}%)</td>
                  <td>{p.nights}</td><td>{p.days_off}</td><td>{p.voids}</td><td>{p.refunds}</td><td>{p.discounts}</td><td>{p.postings}</td>
                  <td>{m(p.amount)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {!!w.recent.length && (
        <ul className="muted" style={{ margin: 0, paddingLeft: 18 }}>
          {w.recent.slice(0, 6).map((r, i) => (
            <li key={i}>
              {when(r.local_at)} {r.class === 'day_off' ? '(day off)' : '(night)'}: {r.name}, {KIND[r.kind].toLowerCase()}
              {r.ref ? ` ${r.ref}` : ''}{r.amount ? `, ${m(r.amount)}` : ''}
            </li>
          ))}
        </ul>
      )}
      <p className="muted" style={{ margin: 0 }}>
        {basis}, in the {w.time_zone} time zone. Last {w.days} days. A pointer, not proof: a night shift or a closing till is normal.
      </p>
    </div>
  );
}
