import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { CheckBackResult, VERDICT } from '@/components/CheckBack';

// Check back on the CEO view: how committed decisions are doing against the books. Hidden until 5204 is
// applied, for people who cannot open it, and while there is nothing to check back on.
export default function CheckBackEntry() {
  const [res, setRes] = useState<CheckBackResult | null>(null);
  useEffect(() => {
    let live = true;
    rpc<CheckBackResult>('planning', 'check_back')
      .then((r) => { if (live) setRes(r); })
      .catch(() => { /* not applied or not allowed: stay hidden */ });
    return () => { live = false; };
  }, []);
  if (!res || (res.items.length === 0 && res.prices.length === 0)) return null;
  const checked = res.items.filter((c) => c.status !== 'waiting');
  const worst = checked.find((c) => c.verdict === 'off_track') ?? checked.find((c) => c.verdict === 'behind');
  return (
    <section className="card row" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 12, flexWrap: 'wrap' }} aria-label="Check back">
      <div>
        <h3 style={{ margin: 0 }}>Did your decisions work?</h3>
        <p className="muted small" style={{ margin: 0 }}>
          {res.items.length} decision(s) and {res.prices.length} price change(s) checked against your books.
          {worst && worst.verdict ? ` ${worst.name}: ${VERDICT[worst.verdict].toLowerCase()}.` : ''}
          {res.record.typical_sales_miss_pct !== null ? ` Forecasts usually miss sales by about ${res.record.typical_sales_miss_pct}%.` : ''}
        </p>
      </div>
      <Link href="/dashboard/analytics/forecast#check-back" className="btn ghost small">Check back</Link>
    </section>
  );
}
