import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import c from '@/styles/ceo.module.css';

// "Cost of waiting" (migration 1600): opportunities and decisions on the CEO view that have been open for a week
// or more, how long each has waited and, where the opportunity has a monthly value, roughly what has gone by
// unclaimed so far (monthly value x days open / 30). Rules only. Hidden until the migration is applied.

type Waiting = {
  min_days: number; missed: number; per_week: number; cash_waiting: number;
  opportunities: { id: string; title: string; status: string; link: string | null; since: string; days: number;
    monthly: number | null; cash: number | null; missed: number | null; per_week: number | null }[];
  decisions: { id: string; question: string; since: string; days: number }[];
};

const days = (n: number) => `${n} day${n === 1 ? '' : 's'}`;

// `stamp` changes whenever an opportunity or decision changes status, so the list reloads with the page.
export default function CeoWaiting({ base, stamp }: { base: string; stamp: string }) {
  const [d, setD] = useState<Waiting | null>(null);
  useEffect(() => {
    rpc<Waiting>('analytics', 'ceo_waiting').then(setD).catch(() => setD(null));
  }, [stamp]);
  if (!d || (!d.opportunities.length && !d.decisions.length)) return null;

  const summary = [
    d.missed > 0 ? `about ${money(d.missed, base)} not yet gained` : '',
    d.per_week > 0 ? `${money(d.per_week, base)} more each week` : '',
    d.cash_waiting > 0 ? `${money(d.cash_waiting, base)} cash still to collect` : ''
  ].filter(Boolean).join(' · ');

  return (
    <section className="card" aria-label="Cost of waiting">
      <div className={c.sectionHead}>
        <h2>Cost of waiting</h2>
        {summary && <span className="muted small">{summary}</span>}
      </div>
      <p className="muted small" style={{ margin: '4px 0 8px' }}>
        Items open for {days(d.min_days)} or more. Money not yet gained is the monthly value shown for the opportunity,
        times the days it has been open, divided by 30. It is an estimate, not a loss on your books.
      </p>
      {d.opportunities.length > 0 && (
        <ol className={c.opps}>
          {d.opportunities.map((o) => (
            <li key={o.id} className={c.opp}>
              <span className={c.rank} aria-label={`Open ${days(o.days)}`}>{o.days}d</span>
              <div>
                <p className={c.oppTitle}>{o.title}</p>
                <p className={c.oppMeta}>
                  Open since {new Date(o.since).toLocaleDateString(undefined, { day: 'numeric', month: 'short' })}
                  {o.status === 'in_progress' ? ' · In progress' : ' · Not started'}
                  {o.monthly ? ` · worth about ${money(o.monthly, base)} a month` : ''}
                </p>
              </div>
              <div className={c.money}>
                {o.missed ? <><strong>{money(o.missed, base)}</strong><span>not yet gained</span></> : null}
                {o.cash ? <><strong>{money(o.cash, base)}</strong><span>cash waiting</span></> : null}
              </div>
              {o.link && <div className={c.oppActions}><Link className="btn ghost small" href={o.link}>Open</Link></div>}
            </li>
          ))}
        </ol>
      )}
      {d.decisions.length > 0 && (
        <>
          <h3 style={{ margin: '12px 0 4px' }}>Decisions still open</h3>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {d.decisions.map((x) => <li key={x.id}>{x.question} <span className="muted small">· waiting {days(x.days)}</span></li>)}
          </ul>
        </>
      )}
    </section>
  );
}
