import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Payment habit shift (6800): customers now paying much slower than their own past average, counting open invoices that
// are already older than their usual, so a customer who has quietly stopped paying shows up before it becomes bad debt.
// Owners, admins and accountants only. Rules only, no AI. Hides itself until 6800 is applied, when the person may not
// see it, or when nobody has shifted.

type Cust = {
  id: string; name: string; usual_days: number; usual_payments: number; now_days: number; recent_payments: number;
  recent_days: number | null; open_past_usual: number; extra_days: number; ratio: number;
  strength: 'strong' | 'clear'; stage: 'early' | 'late'; owed: number; at_risk: number;
  oldest_open_days: number | null; max_past_due: number | null;
};
type Shift = {
  base: string;
  totals: { with_baseline: number; shifted: number; strong: number; early: number; at_risk: number; at_risk_early: number };
  customers: Cust[];
};

const SHOWN = 8;

function why(c: Cust): string {
  const parts: string[] = [];
  if (c.recent_payments > 0 && c.recent_days != null) parts.push(`${c.recent_payments} recent payment${c.recent_payments === 1 ? '' : 's'} took about ${Math.round(c.recent_days)} days`);
  if (c.open_past_usual > 0) parts.push(`${c.open_past_usual} open invoice${c.open_past_usual === 1 ? ' is' : 's are'} already past their usual`);
  return parts.join('; ');
}

export default function PaymentHabitShift() {
  const [d, setD] = useState<Shift | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Shift>('analytics', 'ps6800_payment_shift').then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, []);

  if (!d || !d.totals || d.totals.shifted === 0) return null;
  const t = d.totals;

  return (
    <section className="card stack" id="pay-shift" aria-label="Payment habit shift">
      <span className="muted">Payment habit shift</span>
      <strong style={{ fontSize: 22 }}>
        {t.shifted} customer{t.shifted === 1 ? ' is' : 's are'} paying much slower than usual
      </strong>
      <p className="muted" style={{ margin: 0 }}>
        {t.early > 0 ? `${t.early} still early enough to collect: ${money(t.at_risk_early, d.base)} is already past their usual days to pay. ` : ''}
        Compared with each customer's own last year, not with the terms.
      </p>
      <ul style={{ margin: 0, paddingLeft: 18 }}>
        {d.customers.slice(0, SHOWN).map((c) => (
          <li key={c.id} style={{ marginBottom: 6 }}>
            <strong>{c.name}</strong>{' '}
            <span style={{ color: c.strength === 'strong' ? 'var(--bad)' : 'var(--warn, #b54708)' }}>
              usually {Math.round(c.usual_days)} days, now about {Math.round(c.now_days)}
            </span>
            {c.stage === 'late' && <span className="muted"> · already over 90 days past due</span>}
            <br />
            <span className="muted small">
              {why(c)}{c.at_risk > 0 ? ` · ${money(c.at_risk, d.base)} at risk` : ''}{c.owed > c.at_risk ? ` · owes ${money(c.owed, d.base)} in all` : ''}
            </span>
          </li>
        ))}
      </ul>
      {d.customers.length > SHOWN && <span className="muted small">and {d.customers.length - SHOWN} more</span>}
    </section>
  );
}
