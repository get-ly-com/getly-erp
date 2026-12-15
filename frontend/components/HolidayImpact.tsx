import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Holiday impact planner (migration 6140): public holidays in the next 60 days, what they do to sales, who is rostered and
// what the holiday pay premium costs. Owners and admins only; hides until 6140 is applied, for anyone else, or with no holidays.

type Overlap = { kind: 'season_prep' | 'peak_staff'; text: string; link: string };
type Holiday = {
  date: string; name: string; weekday: string; days_away: number; status: 'ok' | 'no_last_year' | 'no_recent_sales';
  basis: string; change_pct: number | null; expected_sales: number | null; normal_day: number | null;
  rostered_people: number; rostered_hours: number; open_shifts: number; needed_people: number | null; gap_people: number | null;
  premium_cost: number | null; extra_staff_cost: number | null; overlaps: Overlap[]; text: string;
};
type Plan = {
  status: 'ok' | 'no_holidays' | 'no_country'; currency: string; sentence: string; holidays: Holiday[];
  multiplier: number | null; multiplier_source: string | null;
  summary?: { premium_cost: number; extra_staff_cost: number; short_staffed: number };
};

const day = (d: string) => new Date(`${d}T00:00:00`).toLocaleDateString(undefined, { weekday: 'short', day: 'numeric', month: 'short' });

export default function HolidayImpact() {
  const [p, setP] = useState<Plan | null>(null);
  useEffect(() => { rpc<Plan>('hr', 'holiday_impact').then(setP).catch(() => setP(null)); }, []);
  if (!p || p.status !== 'ok' || !p.holidays.length) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, p.currency);
  const s = p.summary;

  return (
    <section className="card stack" id="holiday-impact" aria-label="Holiday impact planner">
      <span><NewTag /><span className="muted">Holiday impact, next 60 days</span></span>
      <p style={{ margin: 0 }}>{p.sentence}</p>
      {s && (s.premium_cost > 0 || s.extra_staff_cost > 0) && (
        <p className="muted" style={{ margin: 0 }}>
          Holiday pay premium on the current rota {m(s.premium_cost)}
          {s.extra_staff_cost > 0 ? ` · Extra staff to cover the gaps ${m(s.extra_staff_cost)}` : ''}
          {p.multiplier ? ` · Pay rate x${p.multiplier} (${p.multiplier_source})` : ''}
        </p>
      )}
      <ul className="stack" style={{ listStyle: 'none', margin: 0, padding: 0 }}>
        {p.holidays.map((h) => {
          const short = (h.gap_people ?? 0) >= 1;
          return (
            <li key={h.date} className="stack" style={{ gap: 2 }}>
              <strong>{h.name} <span className="muted" style={{ fontWeight: 400 }}>{day(h.date)}, in {h.days_away} day{h.days_away === 1 ? '' : 's'}</span></strong>
              <span>{h.text}</span>
              <span className="muted">
                {h.rostered_people} rostered ({h.rostered_hours} h){h.open_shifts ? `, ${h.open_shifts} open shift${h.open_shifts === 1 ? '' : 's'}` : ''}
                {h.needed_people != null ? ` · needs about ${h.needed_people}` : ''}
                {h.premium_cost != null ? ` · premium ${m(h.premium_cost)}` : ''}
                {h.extra_staff_cost ? ` · extra staff ${m(h.extra_staff_cost)}` : ''}
                {h.basis === 'same date last year' && h.status === 'ok' ? ' · compared with the same date last year' : ''}
              </span>
              {short && <Link href="/dashboard/hr/rota">Fill the rota</Link>}
              {h.overlaps.map((o) => <Link key={o.kind} href={o.link} className="muted">{o.text}</Link>)}
            </li>
          );
        })}
      </ul>
    </section>
  );
}
