import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// A small way into Fix profit from the CEO view. Stays hidden until migration 3030 is applied and for people who
// cannot open it (the cheap scenarios list is used as the check).
export default function FixProfitEntry() {
  const [ok, setOk] = useState(false);
  useEffect(() => {
    let live = true;
    rpc('analytics', 'fix_scenarios').then(() => { if (live) setOk(true); }).catch(() => { /* not applied or not allowed: stay hidden */ });
    return () => { live = false; };
  }, []);
  if (!ok) return null;
  return (
    <section className="card row" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 12, flexWrap: 'wrap' }} aria-label="Fix profit">
      <div>
        <h3 style={{ margin: 0 }}>Why are we losing money?</h3>
        <p className="muted small" style={{ margin: 0 }}>Causes ranked by money with the records behind them, what-if scenarios, and a plan you can track.</p>
      </div>
      <Link href="/dashboard/analytics/fix-profit" className="btn ghost small">Open Fix profit</Link>
    </section>
  );
}
