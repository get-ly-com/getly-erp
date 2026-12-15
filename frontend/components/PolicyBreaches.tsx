import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Expense policy breaches (migration 7380): the pattern view on top of the policy check (5890). Which categories and which
// people break policy most, repeat breakers, and this period against the one before. Rules only; it only reads claims.
// Owners, admins and accountants; hidden until 7380 is applied.

type Code = 'duplicate' | 'split' | 'over_limit' | 'missing_receipt' | 'weekend';
type Category = { category: string; claims: number; breached: number; amount: number; top_rule: Code | null };
type Person = { employee_id: string; person: string; claims: number; breached: number; amount: number;
  rules: Partial<Record<Code, number>>; prev_breached: number; repeat: boolean };
type Report = { currency: string; days: number; is_on: boolean; claims: number; breached: number; breached_amount: number;
  prev_claims: number; prev_breached: number; by_code: Partial<Record<Code, number>>; by_category: Category[]; by_person: Person[] };

const LABEL: Record<Code, string> = {
  duplicate: 'duplicate', split: 'split claim', over_limit: 'over the limit', missing_receipt: 'no receipt', weekend: 'weekend or holiday'
};
const SHOWN = 6;
const pct = (a: number, b: number) => (b > 0 ? Math.round((a * 100) / b) : 0);

export default function PolicyBreaches({ refresh }: { refresh?: unknown }) {
  const [r, setR] = useState<Report | null>(null);
  useEffect(() => { rpc<Report>('analytics', 'pb7380_report').then(setR).catch(() => setR(null)); }, [refresh]);
  if (!r || !r.is_on || r.breached === 0) return null;

  const rate = pct(r.breached, r.claims);
  const prevRate = pct(r.prev_breached, r.prev_claims);
  const trend = r.prev_claims === 0 ? null : rate < prevRate ? `down from ${prevRate}%` : rate > prevRate ? `up from ${prevRate}%` : 'same as before';
  const repeat = r.by_person.filter((p) => p.repeat).length;

  return (
    <section className="card stack" id="policy-breaches" aria-label="Expense policy breaches">
      <div className="page-head">
        <h2>Policy breaches, last {r.days} days {repeat > 0 && <span className="count-pill">{repeat}</span>}</h2>
      </div>
      <p style={{ margin: 0 }}>
        {r.breached} of {r.claims} claims ({rate}%{trend ? `, ${trend} the ${r.days} days before` : ''}) broke policy,
        worth {money(r.breached_amount, r.currency)}.
        {repeat > 0 ? ` ${repeat} ${repeat === 1 ? 'person has' : 'people have'} 3 or more.` : ''}
      </p>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Who</th><th>Breaches</th><th>Rules broken</th><th>Amount</th><th>Before</th></tr></thead>
          <tbody>
            {r.by_person.slice(0, SHOWN).map((p) => (
              <tr key={p.employee_id}>
                <td>{p.person}{p.repeat && <span className="badge warn" style={{ marginLeft: 6 }}>repeat</span>}</td>
                <td>{p.breached} of {p.claims}</td>
                <td className="muted">{Object.entries(p.rules).map(([c, n]) => `${n} ${LABEL[c as Code] ?? c}`).join(', ')}</td>
                <td>{money(p.amount, r.currency)}</td>
                <td className="muted">{p.prev_breached}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Category</th><th>Breaches</th><th>Most common</th><th>Amount</th></tr></thead>
          <tbody>
            {r.by_category.slice(0, SHOWN).map((c) => (
              <tr key={c.category}>
                <td>{c.category}</td>
                <td>{c.breached} of {c.claims} ({pct(c.breached, c.claims)}%)</td>
                <td className="muted">{c.top_rule ? LABEL[c.top_rule] ?? c.top_rule : ''}</td>
                <td>{money(c.amount, r.currency)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="muted" style={{ margin: 0 }}>Each claim and its reason is in the policy check above. This view only reads claims.</p>
    </section>
  );
}
