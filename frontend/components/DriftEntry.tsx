import Link from 'next/link';
import { useEffect, useState } from 'react';
import { money } from '@/lib/planning';
import { DriftResult, loadDrift } from '@/components/DriftWatch';

// CEO view card for Who's drifting away. Hidden until 5410 is applied and while nobody is drifting.
export default function DriftEntry() {
  const [res, setRes] = useState<DriftResult | null>(null);
  useEffect(() => {
    let live = true;
    loadDrift().then((r) => { if (live) setRes(r); }).catch(() => { /* not applied or not allowed: stay hidden */ });
    return () => { live = false; };
  }, []);
  if (!res || res.items.length === 0) return null;
  const top = res.items[0];
  return (
    <section className="card row" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 12, flexWrap: 'wrap' }} aria-label="Who's drifting away">
      <div>
        <h3 style={{ margin: 0 }}>Who&apos;s drifting away</h3>
        <p className="muted small" style={{ margin: 0 }}>
          {res.items.length} customer(s) worth {money(res.at_risk, res.currency)} a year are slipping. Biggest: {top.name}. {top.why}.
        </p>
      </div>
      <Link href="/dashboard/accounting/customers#drift" className="btn ghost small">See who</Link>
    </section>
  );
}
