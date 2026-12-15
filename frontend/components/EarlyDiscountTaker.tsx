import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Early-pay discount taker (5910): supplier early-payment discounts on open bills, worth taking only when the
// 13-week cash forecast stays above the company minimum after paying. Reads analytics.early_pay_discounts, which
// reuses bill terms (payment_terms), open bills and the forecast (1646). Opposite move to Cash unlock (5630), which
// covers suppliers WITHOUT a discount. Hides until 5910 is applied, when the person can't see cash, or with nothing to show.

type Status = 'take' | 'cash_short' | 'low_return';
type Item = { bill_id: string; bill_number: string; vendor: string | null; balance: number; discount_percent: number; discount: number;
  pay_amount: number; last_day: string; days_left: number; due_date: string; days_early: number; annual_return: number | null;
  status: Status; why: string; lowest_cash_after: number };
export type EarlyPayResult = { currency: string; min_cash: number; hurdle_pct: number; tight: boolean; lowest_before: number;
  take_count: number; take_discount: number; take_pay: number; take_annual_return: number | null;
  wait_count: number; wait_discount: number; low_return_count: number; total: number; items: Item[] };

const LABEL: Record<Status, string> = { take: 'Take it', cash_short: 'Wait: cash is short', low_return: 'Not worth it' };

export default function EarlyDiscountTaker() {
  const [r, setR] = useState<EarlyPayResult | null>(null);
  useEffect(() => { rpc<EarlyPayResult>('analytics', 'early_pay_discounts').then(setR).catch(() => setR(null)); }, []);
  if (!r || r.total === 0) return null;
  const cur = r.currency;
  const rank: Record<Status, number> = { take: 0, cash_short: 1, low_return: 2 };
  const items = [...r.items].sort((a, b) => rank[a.status] - rank[b.status] || (b.annual_return ?? 0) - (a.annual_return ?? 0));

  return (
    <section className="card" id="early-discount">
      <h3 style={{ marginTop: 0 }}><NewTag />Early-payment discounts</h3>
      <p className="small" style={{ marginTop: 0 }}>
        {r.take_count > 0
          ? <>Take {r.take_count} {r.take_count === 1 ? 'discount' : 'discounts'} to save <b>{money(r.take_discount, cur)}</b> by paying {money(r.take_pay, cur)} early
              {r.take_annual_return != null ? <>, about {r.take_annual_return}% a year</> : null}. Your cash stays above your line.</>
          : <>No discount can be taken safely right now.</>}
        {r.wait_count > 0 && <> {r.wait_count} more {r.wait_count === 1 ? 'is' : 'are'} worth it but cash is too short.</>}
      </p>
      {r.tight && (
        <p className="small muted" style={{ marginTop: 0 }}>
          Your forecast dips under your line, so paying early is held back. See <Link href="/dashboard/analytics/forecast#cash-unlock">Cash unlock</Link> for ways to free cash.
        </p>
      )}
      <div className="stack" style={{ gap: 8 }}>
        {items.map((i) => (
          <div key={i.bill_id} className="card">
            <div><b>{i.vendor || 'Supplier'} {i.bill_number}</b> · {LABEL[i.status]}</div>
            <div className="small">
              {i.discount_percent}% off saves {money(i.discount, cur)}: pay {money(i.pay_amount, cur)} by {formatDate(i.last_day)} ({i.days_left <= 0 ? 'today' : `${i.days_left} day${i.days_left === 1 ? '' : 's'} left`})
              instead of {money(i.balance, cur)} on {formatDate(i.due_date)}. That is {i.annual_return ?? 0}% a year for paying {i.days_early} days early.
            </div>
            <div className="small muted">{i.why}</div>
          </div>
        ))}
      </div>
    </section>
  );
}
