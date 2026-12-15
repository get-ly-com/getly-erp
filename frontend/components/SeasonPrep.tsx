import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Season prep planner (migration 5740): last year's busiest weeks, and what to order, staff and set aside before they come round again.
// Owners, admins and accountants only; for anyone else, before 5740 is applied, or when no clear season is near, nothing is drawn.

type Item = { item_id: string; name: string; order_qty: number; cost: number; order_by: string; vendor: string | null };
type Step = { kind: 'stock' | 'staff' | 'cash'; title: string; detail: string; due: string; link: string };
type Prep = {
  status: 'none' | 'later' | 'prep_open' | 'in_season'; currency: string; sentence: string; prep_start?: string; days_to_prep?: number;
  window?: { start: string; end: string; weeks: number; lift: number };
  items?: Item[]; items_covered?: number; stock_cost?: number; extra_cash?: number;
  staff?: { extra_hours: number; extra_hours_week: number; usual_hours_week: number; peak_hours_week: number } | null;
  cash?: { covered: boolean; short_by: number } | null; checklist?: Step[];
};

const day = (d: string) => new Date(`${d}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });

export default function SeasonPrep({ tenant }: { tenant: string }) {
  const [p, setP] = useState<Prep | null>(null);

  useEffect(() => {
    let live = true;
    setP(null);
    rpc<Prep>('analytics', 'season_prep').then((d) => live && setP(d)).catch(() => live && setP(null));
    return () => { live = false; };
  }, [tenant]);

  if (!p || p.status === 'none' || !p.window) return null;
  if (p.status === 'later' && (p.days_to_prep ?? 99) > 14) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, p.currency);
  const steps = p.checklist ?? [];
  const short = p.cash && !p.cash.covered;

  return (
    <section className="card stack" id="season-prep" aria-label="Season prep">
      <span><NewTag /><span className="muted">Season prep</span></span>
      <strong style={{ fontSize: 22 }}>
        {p.status === 'in_season' ? 'Busy stretch on now' : `Busy stretch from ${day(p.window.start)}`}
      </strong>
      <p style={{ margin: 0 }}>{p.sentence}</p>
      {p.status === 'later' && p.prep_start && <p className="muted" style={{ margin: 0 }}>Prep opens on {day(p.prep_start)}.</p>}
      {!!steps.length && (
        <ol style={{ margin: 0, paddingLeft: 18 }}>
          {steps.map((s) => (
            <li key={s.kind} style={{ marginBottom: 6 }}>
              <Link href={s.link}>{s.title}</Link>{' '}
              <span className="muted">(by {day(s.due)})</span>
              <div className="muted">{s.detail}</div>
            </li>
          ))}
        </ol>
      )}
      {!!p.items?.length && (
        <p className="muted" style={{ margin: 0 }}>
          Biggest buys: {p.items.slice(0, 4).map((i) => `${i.name} ${i.order_qty} (${m(i.cost)})`).join(', ')}
          {p.items_covered ? ` · ${p.items_covered} top seller${p.items_covered === 1 ? '' : 's'} already covered` : ''}
        </p>
      )}
      {short && <p style={{ margin: 0, color: 'var(--danger, #b42318)' }}>Cash is short by {m(p.cash!.short_by)} once this is spent.</p>}
    </section>
  );
}
