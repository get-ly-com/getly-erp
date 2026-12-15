import NewTag from '@/components/NewTag';
import { useCallback, useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';

// Credit terms advisor (5730): per customer, how long they really take to pay, how much they owe against their
// limit, and the terms and limit the rules suggest, with the rule that produced them. One tap writes the suggestion
// into the customer's existing terms and credit limit. Rules only, no AI. Reminders stay with the auto-chase ladder.
// Owners, admins and accountants only; hides until 5730 is applied or when the person may not see it.

type Rule = 'very_late' | 'erratic' | 'reliable' | 'steady_late';
type Cust = {
  id: string; name: string; paid_invoices: number | null; avg_days_to_pay: number | null; habit_days: number | null;
  spread_days: number | null; on_time_pct: number | null; avg_days_late: number | null; slowest_tenth_late: number | null;
  current_terms: number | null; terms_source: string; current_limit: number | null; exposure: number; open_invoices: number;
  oldest_overdue_days: number; over_limit: boolean; over_by: number | null; rule: Rule | null;
  suggested_terms: number | null; suggested_limit: number | null; change_terms: boolean; change_limit: boolean;
};
type Advisor = {
  base: string; totals: { customers: number; with_suggestion: number; over_limit: number; very_late: number; no_history: number };
  customers: Cust[];
};

const RULE_TEXT: Record<Rule, string> = {
  very_late: 'Pays very late: on average over 30 days late, or an invoice more than 60 days overdue. Terms of at most 14 days, and no new credit beyond what they owe now.',
  erratic: 'Pays unpredictably: the days they take vary a lot, or 1 payment in 10 is over 30 days late. Terms of at most 30 days and a tighter limit.',
  reliable: 'Pays on time: 80% or more on time and the slowest 1 in 10 within a week. Keep the terms and allow a roomier limit.',
  steady_late: 'Pays late but consistently. Set terms to match their habit so late stops being a surprise, with a limit sized to sales over those terms.'
};
const RULE_LABEL: Record<Rule, string> = { very_late: 'Very late', erratic: 'Unpredictable', reliable: 'Reliable', steady_late: 'Steady but late' };
const SHOWN = 10;

export default function CreditTermsAdvisor({ onApplied }: { onApplied?: () => void }) {
  const [a, setA] = useState<Advisor | null>(null);
  const [all, setAll] = useState(false);
  const { run, busy } = useSubmit();
  const load = useCallback(() => { rpc<Advisor>('analytics', 'credit_terms_advisor').then(setA).catch(() => setA(null)); }, []);
  useEffect(load, [load]);
  if (!a || a.totals.customers === 0) return null;

  const cur = (v: number | null) => (v === null || v === undefined ? '-' : money(v, a.base));
  const rows = all ? a.customers : a.customers.slice(0, SHOWN);
  const apply = (c: Cust) => run(async () => {
    try {
      const r = await rpc<{ applied: boolean; reason?: string }>('analytics', 'credit_terms_apply', { p_customer: c.id });
      if (r.applied) { toast.success(`Updated terms and limit for ${c.name}`); load(); onApplied?.(); }
      else toast.error(r.reason === 'no change needed' ? 'Already at the suggested terms and limit' : 'Nothing was changed');
    } catch (e: any) { toast.error(e?.message || 'Could not apply'); }
  });

  return (
    <section className="card" id="credit-terms" aria-labelledby="credit-terms-title">
      <h2 id="credit-terms-title" style={{ marginTop: 0 }}><NewTag />Suggested credit terms and limits</h2>
      <p className="muted" style={{ marginTop: 0 }}>
        Based on how each customer has actually paid over the last two years. Customers need at least 3 paid invoices before a
        suggestion is made. Applying changes the customer&apos;s payment terms and credit limit only.
      </p>
      <p className="small">
        <b>{a.totals.with_suggestion}</b> with a suggested change ·{' '}
        <b className={a.totals.over_limit > 0 ? 'text-danger' : ''}>{a.totals.over_limit}</b> over their limit ·{' '}
        <b className={a.totals.very_late > 0 ? 'text-danger' : ''}>{a.totals.very_late}</b> paying very late
      </p>
      <div className="table-wrap"><table>
        <thead><tr>
          <th>Customer</th><th className="num">Pays in (days)</th><th className="num">Owes now</th>
          <th className="num">Terms now</th><th className="num">Limit now</th><th>Suggested</th><th />
        </tr></thead>
        <tbody>{rows.map((c) => (
          <tr key={c.id}>
            <td>
              <b>{c.name}</b>
              <div className="muted small">
                {c.rule === null ? 'Fewer than 3 paid invoices, no suggestion yet'
                  : `${c.paid_invoices} paid invoices · ${c.on_time_pct}% on time`}
              </div>
            </td>
            <td className="num" title={c.rule ? `Usually within ${c.habit_days} days; varies by about ${c.spread_days} days; the slowest 1 in 10 is ${c.slowest_tenth_late} days after the due date` : undefined}>
              {c.avg_days_to_pay ?? '-'}
              {c.rule && <div className="muted small">spread {c.spread_days}</div>}
            </td>
            <td className="num">
              {cur(c.exposure)}
              {c.over_limit && <div className="small text-danger">over limit by {cur(c.over_by)}</div>}
              {c.oldest_overdue_days > 0 && <div className="muted small">oldest {c.oldest_overdue_days} days overdue</div>}
            </td>
            <td className="num">{c.current_terms === null ? '-' : `${c.current_terms} days`}
              <div className="muted small">{c.rule ? `from ${c.terms_source}` : ''}</div></td>
            <td className="num">{c.current_limit ? cur(c.current_limit) : <span className="muted">none set</span>}</td>
            <td>
              {c.rule === null ? <span className="muted">-</span> : (
                <span title={RULE_TEXT[c.rule]}>
                  <span className={`badge ${c.rule === 'very_late' ? 'failed' : c.rule === 'erratic' ? 'pending' : ''}`}>{RULE_LABEL[c.rule]}</span>
                  <div className="small">
                    {c.suggested_terms} days{c.change_terms ? <b> (change)</b> : ' (same)'} · limit {cur(c.suggested_limit)}{c.change_limit ? <b> (change)</b> : ' (same)'}
                  </div>
                  <div className="muted small">{RULE_TEXT[c.rule].split(':')[0]}</div>
                </span>
              )}
            </td>
            <td>{c.rule && (c.change_terms || c.change_limit) && (
              <button type="button" className="btn" disabled={busy} onClick={() => apply(c)}>Apply</button>
            )}</td>
          </tr>
        ))}</tbody>
      </table></div>
      {a.customers.length > SHOWN && (
        <p className="small"><button type="button" className="btn" onClick={() => setAll(!all)}>{all ? 'Show fewer' : `Show all ${a.customers.length}`}</button></p>
      )}
      <p className="muted small">
        Hover a suggestion to see the rule. Limit = sales per day (last 12 months) x (terms + average days late) x 1.5 for reliable payers,
        1.0 when steady but late, 0.75 when unpredictable, never under 1.2 x their biggest invoice; for very late payers it equals what they owe.
        Overdue reminders are sent by the auto-chase ladder, not from here.
      </p>
    </section>
  );
}
