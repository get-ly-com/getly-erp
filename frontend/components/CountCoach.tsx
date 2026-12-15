import NewTag from '@/components/NewTag';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { formatDate, money } from '@/lib/api';
import { toast } from '@/components/Toast';

// Stock Count Coach (migration 5700): what to count today (A items more often, late and shaky ones first), and where
// count gaps keep happening, by item and by counter. Reuses the ABC classes and count rhythm already set on the ABC page,
// and the cycle count sheets (Bins and cycle counts). Hides itself until 5700 is applied or when no stock is held.

type Item = {
  item_id: string; sku: string; name: string; bin: string | null; quantity: number; class: 'A' | 'B' | 'C';
  every_days: number; last_counted: string | null; days_late: number; value: number; reasons: string[];
};
type Place = { location_id: string; location: string; count: number; item_ids: string[]; items: Item[] };
type Gap = { item_id: string; sku: string; name: string; counted: number; off: number; net_units: number; net_value: number; abs_value: number; last_off: string | null; repeat: boolean };
type Counter = { user_id: string | null; name: string; lines: number; off: number; off_pct: number; gap_pct: number | null; team_gap_pct: number | null; net_value: number; flag: boolean };
type Coach = {
  sentence: string; is_manager: boolean; window_days: number;
  plan: { spots: number; due: number; listed: number; backlog: number; a_overdue: number; never_counted: number; quota: number; locations: Place[] };
  accuracy: { lines: number; accuracy_pct: number | null; last_30_pct: number | null; prev_30_pct: number | null; last_30_lines: number; net_value: number };
  items: Gap[]; counters: Counter[] | null;
};

const SHOWN = 5;

export default function CountCoach({ tenant }: { tenant: string }) {
  const router = useRouter();
  const [c, setC] = useState<Coach | null>(null);
  const [open, setOpen] = useState<Record<string, boolean>>({});
  const [busy, setBusy] = useState<string | null>(null);

  useEffect(() => {
    let live = true;
    setC(null);
    rpc<Coach>('inventory', 'count_coach').then((d) => live && setC(d)).catch(() => live && setC(null));
    return () => { live = false; };
  }, [tenant]);

  if (!c || c.plan.spots === 0) return null;
  const { plan, accuracy: a } = c;

  const start = async (p: Place) => {
    setBusy(p.location_id);
    try {
      const id = await rpc<string>('procure', 'start_cycle_count', { p_location: p.location_id, p_bin: null, p_items: p.item_ids });
      toast.success('Count started', { detail: `${p.count} items at ${p.location}` });
      router.push(`/dashboard/inventory/counts/${id}`);
    } catch (err: any) {
      toast.error('Could not start the count', { detail: err?.message });
      setBusy(null);
    }
  };

  const trend = a.last_30_pct != null && a.prev_30_pct != null ? Math.round(a.last_30_pct - a.prev_30_pct) : null;
  const flagged = (c.counters || []).filter((x) => x.flag);

  return (
    <section className="card stack" id="count-coach" aria-label="Stock count coach">
      <span><NewTag /><span className="muted">Stock count coach</span></span>
      <strong style={{ fontSize: 22 }}>{plan.listed === 0 ? 'Nothing to count today' : `Count ${plan.listed} ${plan.listed === 1 ? 'item' : 'items'} today`}</strong>
      <p style={{ margin: 0 }}>{c.sentence}</p>

      {plan.locations.map((p) => {
        const all = !!open[p.location_id];
        return (
          <div key={p.location_id} className="stack" style={{ gap: 4 }}>
            <div className="row-actions" style={{ justifyContent: 'space-between' }}>
              <strong>{p.location} ({p.count})</strong>
              <button type="button" className="primary" disabled={busy !== null} aria-busy={busy === p.location_id || undefined} onClick={() => start(p)}>
                {busy === p.location_id ? 'Starting…' : `Start this count`}
              </button>
            </div>
            <ul style={{ margin: 0, paddingLeft: 18 }}>
              {(all ? p.items : p.items.slice(0, SHOWN)).map((i) => (
                <li key={i.item_id}>
                  <strong>{i.name}</strong> <span className="muted">class {i.class}{i.bin ? `, bin ${i.bin}` : ''}, {money(i.value)} on hand</span>
                  <div className="muted" style={{ fontSize: 13 }}>{i.reasons.join('. ')}</div>
                </li>
              ))}
            </ul>
            {p.items.length > SHOWN && (
              <button type="button" onClick={() => setOpen({ ...open, [p.location_id]: !all })}>{all ? 'Show fewer' : `Show all ${p.items.length}`}</button>
            )}
          </div>
        );
      })}

      <p className="muted" style={{ margin: 0 }}>
        {a.lines > 0
          ? `Counts matched the books on ${a.accuracy_pct}% of lines over the last ${c.window_days} days${trend != null ? ` (${trend >= 0 ? '+' : ''}${trend} points against the 30 days before)` : ''}. Net gap ${money(a.net_value)}.`
          : 'No finished counts yet, so there is no gap history. Counts start the history.'}
      </p>

      {c.items.length > 0 && (
        <div className="stack" style={{ gap: 4 }}>
          <strong>Items that keep coming up short or over</strong>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {c.items.slice(0, SHOWN).map((g) => (
              <li key={g.item_id}>
                {g.name}: off in {g.off} of {g.counted} {g.counted === 1 ? 'count' : 'counts'}, {g.net_units > 0 ? '+' : ''}{g.net_units} units ({money(g.net_value)} net)
                {g.repeat ? <strong style={{ color: 'var(--warn, #b54708)' }}> repeat</strong> : null}
                {g.last_off ? <span className="muted">, last {formatDate(g.last_off)}</span> : null}
              </li>
            ))}
          </ul>
        </div>
      )}

      {c.counters && c.counters.length > 0 && (
        <div className="stack" style={{ gap: 4 }}>
          <strong>By counter</strong>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {c.counters.slice(0, SHOWN).map((x) => (
              <li key={x.user_id || 'none'}>
                {x.name}: {x.lines} lines, {x.off_pct}% off, {x.gap_pct ?? 0} units off per 100 counted
                {x.flag ? <strong style={{ color: 'var(--danger, #b42318)' }}> well above the team ({x.team_gap_pct})</strong> : null}
              </li>
            ))}
          </ul>
          {flagged.length > 0 && <span className="muted">A flag is a reason to recount with a second person, not proof of anything.</span>}
        </div>
      )}
    </section>
  );
}
