import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Broken pay promises (migration 7100): customers who promised to pay by a date and did not, with the amount still
// short and how often they did it in the last year. Owners, admins and accountants only; for anyone else, or before
// 7100 is applied, nothing is drawn.

type Row = {
  customer_id: string; customer: string; broken: number; kept: number; repeat: boolean;
  promised: number; short: number; owed_now: number; last_broken_on: string; days_since: number;
};
type Breaks = {
  currency: string; grace_days: number;
  totals: { customers: number; repeat_customers: number; broken: number; short: number; kept: number };
  kept_all: number;
  customers: Row[];
};

const SHOWN = 8;

export default function BrokenPayPromises({ tenant }: { tenant: string }) {
  const [b, setB] = useState<Breaks | null>(null);

  useEffect(() => {
    let live = true;
    setB(null);
    rpc<Breaks>('analytics', 'pb7100_breaks').then((d) => live && setB(d)).catch(() => live && setB(null));
    return () => { live = false; };
  }, [tenant]);

  if (!b || !b.customers.length) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, b.currency);
  const t = b.totals;
  const made = t.broken + b.kept_all;
  const keptPct = made > 0 ? Math.round((b.kept_all / made) * 100) : null;

  return (
    <section className="card stack" id="ptp-breaks" aria-label="Broken pay promises">
      <span className="muted">Broken pay promises, last 12 months</span>
      <strong style={{ fontSize: 22 }}>
        {t.broken} broken by {t.customers} customer{t.customers === 1 ? '' : 's'} · {m(t.short)} short
      </strong>
      <p className="muted" style={{ margin: 0 }}>
        {t.repeat_customers} broke more than one promise.
        {keptPct != null ? ` ${keptPct}% of promises due this year were kept.` : ''} A promise counts as broken
        {` ${b.grace_days} day${b.grace_days === 1 ? '' : 's'}`} after its date if the money has not come in.
      </p>
      <table>
        <thead>
          <tr><th>Customer</th><th>Broken</th><th>Short</th><th>Owes now</th><th>Last missed</th></tr>
        </thead>
        <tbody>
          {b.customers.slice(0, SHOWN).map((r) => (
            <tr key={r.customer_id}>
              <td>{r.customer}{r.repeat ? <span style={{ color: 'var(--danger, #b42318)' }}> · repeat</span> : null}</td>
              <td>{r.broken}{r.kept ? <span className="muted"> ({r.kept} kept)</span> : null}</td>
              <td>{m(r.short)}</td>
              <td>{m(r.owed_now)}</td>
              <td>{r.days_since} days ago</td>
            </tr>
          ))}
        </tbody>
      </table>
      {b.customers.length > SHOWN && (
        <p className="muted" style={{ margin: 0 }}>And {b.customers.length - SHOWN} more.</p>
      )}
    </section>
  );
}
