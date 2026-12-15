import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Late interest not charged (migration 7280): late fees and interest the company's own terms allow on overdue invoices that
// nobody has charged. Amounts come from the same calculation as the Late fees tab. Owners, admins and accountants only;
// for anyone else, before 7280 is applied, or when there is nothing to show, nothing is drawn.

type Row = { invoice_id: string; number: string; customer: string; days_overdue: number; uncharged: number; kind: 'never_charged' | 'behind' };
type Gaps = {
  status: 'gaps' | 'clean' | 'no_terms' | 'terms_text_only';
  currency: string; sentence: string | null; run_enabled?: boolean;
  never_charged?: { invoices: number; amount: number };
  behind?: { invoices: number; amount: number };
  waiting?: { charges: number; amount: number };
  total_uncharged?: number;
  top_invoices?: Row[];
};

export default function LateInterestGaps({ tenant }: { tenant: string }) {
  const [g, setG] = useState<Gaps | null>(null);

  useEffect(() => {
    let live = true;
    setG(null);
    rpc<Gaps>('analytics', 'late_interest_gaps').then((d) => live && setG(d)).catch(() => live && setG(null));
    return () => { live = false; };
  }, [tenant]);

  if (!g || g.status === 'no_terms' || g.status === 'clean' || !g.sentence) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, g.currency);
  const rows = g.top_invoices ?? [];

  return (
    <section className="card stack" id="late-interest" aria-label="Late interest not charged">
      <span className="muted">Late interest not charged</span>
      {g.total_uncharged != null && <strong style={{ fontSize: 28, color: 'var(--warn, #b54708)' }}>{m(g.total_uncharged)}</strong>}
      <p style={{ margin: 0 }}>{g.sentence}</p>
      {g.status === 'gaps' && (
        <p className="muted" style={{ margin: 0 }}>
          Never charged {m(g.never_charged?.amount ?? 0)} on {g.never_charged?.invoices ?? 0}
          {' · '}Built up since the last charge {m(g.behind?.amount ?? 0)} on {g.behind?.invoices ?? 0}
          {g.waiting?.charges ? ` · Waiting for a decision ${m(g.waiting.amount)}` : ''}
        </p>
      )}
      {!!rows.length && (
        <ul style={{ margin: 0, paddingLeft: 18 }}>
          {rows.slice(0, 5).map((r) => (
            <li key={r.invoice_id}>
              {r.number} · {r.customer} · {r.days_overdue} days overdue · {m(r.uncharged)}
              {r.kind === 'behind' ? ' (charged before)' : ''}
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}
