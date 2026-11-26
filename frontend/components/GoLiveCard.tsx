import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// Go-live checklist summary (analytics.go_live_checklist, migration 1114) for the Today page and the CEO view.
// Shows how many setup steps are done and the next three still to do, linking to the full checklist. Stays hidden
// when everything is done, and for people who cannot open the checklist (only owners, admins and accountants can).

type Item = { area: string; key: string; title: string; status: 'done' | 'test' | 'todo' | 'na'; detail: string; link: string | null };
type Checklist = { items: Item[]; done: number; applicable: number };

export default function GoLiveCard({ tenant }: { tenant?: string | null }) {
  const [data, setData] = useState<Checklist | null>(null);
  useEffect(() => {
    let live = true;
    setData(null);
    rpc<Checklist>('analytics', 'go_live_checklist').then((d) => { if (live) setData(d); }).catch(() => { /* not allowed or not ready: stay hidden */ });
    return () => { live = false; };
  }, [tenant]);

  if (!data || !data.applicable || data.done >= data.applicable) return null;
  const left = data.items.filter((i) => i.status === 'todo');
  const test = data.items.filter((i) => i.status === 'test');
  const next = [...left, ...test].slice(0, 3);
  const pct = Math.round((data.done / data.applicable) * 100);

  return (
    <section className="card stack" aria-label="Ready to go live">
      <div className="row" style={{ justifyContent: 'space-between', alignItems: 'baseline' }}>
        <h3 style={{ margin: 0 }}>Ready to go live: {data.done} of {data.applicable}</h3>
        <Link href="/dashboard/analytics/go-live" className="small">See the full checklist</Link>
      </div>
      <div role="progressbar" aria-valuemin={0} aria-valuemax={100} aria-valuenow={pct} aria-label="Setup done"
        style={{ height: 6, borderRadius: 3, background: 'var(--border, #e5e7eb)', overflow: 'hidden' }}>
        <div style={{ width: `${pct}%`, height: '100%', background: 'var(--accent, #2563eb)' }} />
      </div>
      <p className="muted small" style={{ margin: 0 }}>
        {left.length ? `${left.length} still to do` : 'Nothing left to set up'}{test.length ? `, ${test.length} still in test mode` : ''}.
      </p>
      <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0, gap: 6 }}>
        {next.map((i) => (
          <li key={i.key} className="row" style={{ justifyContent: 'space-between', gap: 12 }}>
            <span>
              <span className={`badge ${i.status === 'todo' ? 'bad' : 'warn'}`} style={{ marginRight: 8 }}>{i.status === 'todo' ? 'To do' : 'Test mode'}</span>
              {i.title}
            </span>
            {i.link && <Link href={i.link} className="small" style={{ whiteSpace: 'nowrap' }}>Set up</Link>}
          </li>
        ))}
      </ul>
    </section>
  );
}
