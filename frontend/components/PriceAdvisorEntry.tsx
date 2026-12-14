import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// A small way into suggested prices (Pricing page) from the CEO view, with the headline number. Stays hidden
// until migration 5203 is applied, for people who cannot open it, and when there is nothing to suggest.
export default function PriceAdvisorEntry() {
  const [res, setRes] = useState<{ currency: string; gain_year: number } | null>(null);
  useEffect(() => {
    let live = true;
    rpc<{ currency: string; gain_year: number }>('analytics', 'price_advice')
      .then((r) => { if (live) setRes(r); })
      .catch(() => { /* not applied or not allowed: stay hidden */ });
    return () => { live = false; };
  }, []);
  if (!res || res.gain_year <= 0) return null;
  return (
    <section className="card row" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 12, flexWrap: 'wrap' }} aria-label="Suggested prices">
      <div>
        <h3 style={{ margin: 0 }}>Are your prices right?</h3>
        <p className="muted small" style={{ margin: 0 }}>
          About {money(res.gain_year, res.currency)} a year from suggested prices, worked out from your own invoices and supplier bills.
        </p>
      </div>
      <Link href="/dashboard/analytics/pricing" className="btn ghost small">See suggested prices</Link>
    </section>
  );
}
