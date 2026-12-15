import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Cash drawer variance (migration 6970): till over/short by cashier and by till over the last 30 days, and repeat offenders.
// Owners, admins and accountants only; for anyone else, or before 6970 is applied, nothing is drawn.

type Cashier = {
  user_id: string | null; name: string; shifts: number; short_shifts: number; over_shifts: number; off_pct: number;
  short: number; over: number; net: number; tills: number; flags: ('repeat_short' | 'often_over')[];
  evidence: { shift: number; till: string; when: string; amount: number }[];
};
type Till = { till: string; shifts: number; short_shifts: number; over_shifts: number; short: number; over: number; net: number; cashiers: number };
type Report = {
  currency: string; days: number; repeat_offenders: number; rule: string;
  totals: { shifts: number; off_shifts: number; short: number; over: number; net: number };
  previous: { shifts: number; off_shifts: number; short: number; net: number };
  cashiers: Cashier[]; tills: Till[];
};

export default function DrawerVariance({ tenant }: { tenant: string }) {
  const [r, setR] = useState<Report | null>(null);

  useEffect(() => {
    let live = true;
    setR(null);
    rpc<Report>('commerce', 'drawer_variance').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [tenant]);

  if (!r || !r.totals.shifts) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, r.currency);
  const t = r.totals;
  const flagged = r.cashiers.filter((c) => c.flags.length > 0);

  return (
    <section className="card stack" id="drawer-variance" aria-label="Cash drawer variance">
      <span className="muted">Cash drawer variance, last {r.days} days</span>
      <strong style={{ fontSize: 24, color: flagged.length ? 'var(--danger, #b42318)' : undefined }}>
        {flagged.length ? `${flagged.length} repeat ${flagged.length === 1 ? 'cashier' : 'cashiers'} to look at` : `${t.off_shifts} of ${t.shifts} shifts off`}
      </strong>
      <p style={{ margin: 0 }}>
        Short {m(t.short)} · over {m(t.over)} · net {m(t.net)}
        {r.previous.shifts > 0 ? ` (previous ${r.days} days: ${r.previous.off_shifts} of ${r.previous.shifts} shifts off, short ${m(r.previous.short)})` : ''}
      </p>
      {flagged.map((c) => (
        <p key={c.user_id || 'none'} style={{ margin: 0 }}>
          <strong>{c.name}</strong>{' '}
          {c.flags.includes('repeat_short') ? `short on ${c.short_shifts} of ${c.shifts} shifts (${m(c.short)})` : `over on ${c.over_shifts} of ${c.shifts} shifts (${m(c.over)})`}
          {c.evidence.length > 0 && <span className="muted"> · {c.evidence.map((e) => `shift ${e.shift} ${e.till} ${m(e.amount)}`).join(', ')}</span>}
        </p>
      ))}
      <div className="table-wrap">
        <table>
          <thead><tr><th>Cashier</th><th className="num">Shifts</th><th className="num">Off</th><th className="num">Short</th><th className="num">Over</th></tr></thead>
          <tbody>
            {r.cashiers.slice(0, 8).map((c) => (
              <tr key={c.user_id || 'none'}><td>{c.name}</td><td className="num">{c.shifts}</td><td className="num">{c.short_shifts + c.over_shifts}</td><td className="num">{m(c.short)}</td><td className="num">{m(c.over)}</td></tr>
            ))}
          </tbody>
        </table>
      </div>
      {r.tills.length > 1 && (
        <p className="muted" style={{ margin: 0 }}>
          By till: {r.tills.map((x) => `${x.till} ${x.short_shifts + x.over_shifts}/${x.shifts} off, net ${m(x.net)}`).join(' · ')}
        </p>
      )}
      <p className="muted small" style={{ margin: 0 }}>{r.rule} A reason to look, not proof.</p>
    </section>
  );
}
