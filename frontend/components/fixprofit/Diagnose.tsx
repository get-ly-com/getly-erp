import Link from 'next/link';
import { useState } from 'react';
import EmptyState from '@/components/EmptyState';
import { Card, Stat } from '@/components/PlanningKit';
import { currentTenantId } from '@/lib/db';
import { money } from '@/lib/planning';
import { getSupabase } from '@/lib/supabase';
import s from '@/styles/fixprofit.module.css';
import { Diagnosis } from './types';

// Step 1: why are we losing money. Causes from analytics.fix_diagnose, ranked by money, each with the records
// behind it. Tick causes to plan them. The optional summary goes through /api/analytics/fix-summary (aiFor).

const SKIP_LABEL: Record<string, string> = {
  loss_customers: 'Margin by customer', discounting: 'Discounts', supplier_prices: 'Supplier prices', overtime: 'Overtime'
};

export default function Diagnose({ data, picked, onPick, onPlan }: {
  data: Diagnosis; picked: string[]; onPick: (keys: string[]) => void; onPlan: () => void;
}) {
  const cur = data.base || 'USD';
  const [summary, setSummary] = useState<{ text?: string | null; error?: string } | null>(null);
  const [asking, setAsking] = useState(false);

  if (!data.enough_data) {
    return <EmptyState icon="receipt_long" title="Not enough data yet" line={data.reason || 'There is nothing in the books to diagnose yet.'}
      action={{ label: 'Add invoices', href: '/dashboard/accounting' }} />;
  }
  const sm = data.summary!;
  const causes = data.causes || [];
  const profitTotal = causes.filter((c) => c.kind === 'profit').reduce((t, c) => t + Number(c.money || 0), 0);
  const cashTotal = causes.filter((c) => c.kind === 'cash').reduce((t, c) => t + Number(c.money || 0), 0);
  const toggle = (key: string) => onPick(picked.includes(key) ? picked.filter((k) => k !== key) : [...picked, key].slice(0, 10));

  const ask = async () => {
    setAsking(true);
    try {
      const [{ data: session }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
      const r = await fetch('/api/analytics/fix-summary', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${session.session?.access_token || ''}` },
        body: JSON.stringify({ tenant })
      });
      const json = await r.json().catch(() => null);
      if (!r.ok) setSummary({ error: json?.error || 'The summary did not work.' });
      else setSummary({ text: json?.summary || json?.reason || 'Nothing to summarise.' });
    } catch (err: any) {
      setSummary({ error: err.message });
    } finally {
      setAsking(false);
    }
  };

  return (
    <div className="stack">
      <div className="grid-4" style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(170px, 1fr))', gap: 12 }}>
        <Stat label="Profit, last 90 days" value={money(sm.profit_90d, cur)} tone={sm.profit_90d < 0 ? 'bad' : 'good'}
          note={`${money(sm.profit_prev_90d, cur)} in the 90 days before`} />
        <Stat label="Sales earned, last 90 days" value={money(sm.sales_90d, cur)} note={`${money(sm.sales_prev_90d, cur)} in the 90 days before`} />
        <Stat label="Gross margin" value={sm.gross_margin_pct === null ? 'Not booked' : `${sm.gross_margin_pct}%`}
          note={sm.gross_margin_prev_pct === null ? 'No cost of sales booked before' : `${sm.gross_margin_prev_pct}% before`} />
        <Stat label="Found below" value={money(profitTotal, cur)} note={`profit lost, plus ${money(cashTotal, cur)} of cash tied up`} />
      </div>

      <Card title={sm.losing ? 'Why you are losing money' : 'Where money is leaking'}
        aside={<button type="button" className="btn ghost small" onClick={ask} disabled={asking || !causes.length}>{asking ? 'Writing…' : 'Summary in plain words (AI, if switched on)'}</button>}>
        {summary?.text && <p className={s.summary}>{summary.text}</p>}
        {summary?.error && <p className={s.warn}>{summary.error}</p>}
        {!causes.length && <p className="muted">{data.reason}</p>}
        <div className="stack">
          {causes.map((c) => (
            <article key={c.key} className={s.cause}>
              <div className={s.causeHead}>
                <label className={s.causeTitle}>
                  <input type="checkbox" checked={picked.includes(c.key)} onChange={() => toggle(c.key)} aria-label={`Plan a fix for ${c.title}`} />
                  <span>{c.title}<span className={`${s.kind} ${c.kind === 'cash' ? s.kindCash : s.kindProfit}`}>{c.kind === 'cash' ? 'cash tied up' : 'profit lost'}</span></span>
                </label>
                <span className={s.money}>{money(c.money, cur)}</span>
              </div>
              <p className="muted small" style={{ margin: 0 }}>{c.how}</p>
              {c.evidence?.length > 0 && (
                <details>
                  <summary className="small">The records behind it ({c.evidence.length})</summary>
                  <ul className={s.evidence}>
                    {c.evidence.map((e, n) => (
                      <li key={`${e.id}-${n}`}>
                        <span>{e.link ? <Link href={e.link}>{e.label}</Link> : e.label}{e.note && <span className={s.evNote}>{e.note}</span>}</span>
                        <span className={s.money}>{money(e.amount, cur, 2)}</span>
                      </li>
                    ))}
                  </ul>
                </details>
              )}
            </article>
          ))}
        </div>
        {causes.length > 0 && (
          <div className="row" style={{ justifyContent: 'space-between', marginTop: 12, flexWrap: 'wrap', gap: 8 }}>
            <span className="muted small">{picked.length ? `${picked.length} chosen` : 'Tick the causes you want to fix.'}</span>
            <button type="button" className="btn" disabled={!picked.length} onClick={onPlan}>Plan the fix</button>
          </div>
        )}
      </Card>

      {(data.skipped || []).length > 0 && (
        <Card title="Checks that could not run">
          <ul className={s.list}>
            {data.skipped!.map((k) => <li key={k.key}><strong>{SKIP_LABEL[k.key] || k.key}:</strong> {k.reason}</li>)}
          </ul>
        </Card>
      )}
    </div>
  );
}
