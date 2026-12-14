import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Check back (migration 5204, planning.check_back): decisions you committed to in the simulator, marked against
// your books month by month, applied price changes (5203) before against after, and how far your forecasts
// usually miss. Rules only. Hides itself until 5204 is applied or for people who cannot open the CEO view.

export type Verdict = 'ahead' | 'on_track' | 'too_small_to_tell' | 'behind' | 'off_track';
export type CheckItem = { id: string; name: string; scenario_id: string | null; committed_at: string; note: string | null;
  months: number; checked_months: number; status: 'waiting' | 'tracking' | 'done'; verdict?: Verdict; say: string;
  expected_profit?: number; actual_profit?: number; no_change_profit?: number };
type PriceCheck = { id: string; item: string; changed_on: string; say: string };
export type CheckBackResult = { currency: string; items: CheckItem[]; prices: PriceCheck[];
  record: { checked_months: number; typical_sales_miss_pct: number | null; say: string }; assumptions: string[] };

export const VERDICT: Record<Verdict, string> = {
  ahead: 'Ahead of plan', on_track: 'On track', too_small_to_tell: 'Too small to tell', behind: 'Behind plan', off_track: 'Off track'
};

export default function CheckBack({ canEdit, refreshKey, onLoaded }:
  { canEdit: boolean; refreshKey: number; onLoaded?: (r: CheckBackResult | null) => void }) {
  const [res, setRes] = useState<CheckBackResult | null>(null);
  const [tick, setTick] = useState(0);

  useEffect(() => {
    let live = true;
    rpc<CheckBackResult>('planning', 'check_back')
      .then((r) => { if (live) { setRes(r); onLoaded?.(r); } })
      .catch(() => { if (live) { setRes(null); onLoaded?.(null); } });
    return () => { live = false; };
  }, [refreshKey, tick, onLoaded]);

  if (!res) return null;
  const cur = res.currency;

  const stop = async (c: CheckItem) => {
    if (!(await confirmDialog(`Stop checking back on ${c.name}? What it expected is deleted; the scenario itself stays.`))) return;
    try {
      await rpc('planning', 'sim_uncommit', { p_id: c.id });
      setTick((t) => t + 1);
    } catch (err: any) { toast.error('It wasn’t stopped', { detail: err.message }); }
  };

  return (
    <section id="check-back" aria-label="Check back">
      <h4>Check back</h4>
      <p className="muted small" style={{ marginTop: 0 }}>
        Press <strong>We&apos;re doing this</strong> on a saved scenario to freeze what it expects. Each closed month is then marked against your books.
      </p>
      <p className="small"><strong>Your track record:</strong> {res.record.say}</p>
      {res.items.length === 0 ? <p className="muted small">Nothing to check back on yet.</p> : (
        <ul style={{ listStyle: 'none', padding: 0, margin: 0 }}>
          {res.items.map((c) => (
            <li key={c.id} className="card" style={{ marginBottom: 8 }}>
              <div className="row" style={{ justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
                <strong>{c.name}</strong>
                <span className="small">
                  {c.status === 'waiting' ? 'Waiting for the first month' : `${c.verdict ? VERDICT[c.verdict] : ''} · ${c.checked_months} of ${c.months} months checked`}
                </span>
              </div>
              <p className="small" style={{ margin: '4px 0' }}>{c.say}</p>
              {c.status !== 'waiting' && c.expected_profit !== undefined && (
                <p className="muted small" style={{ margin: 0 }}>
                  Profit so far: {money(c.actual_profit ?? 0, cur)} actual, {money(c.expected_profit, cur)} expected, {money(c.no_change_profit ?? 0, cur)} with no change.
                </p>
              )}
              <p className="muted small" style={{ margin: 0 }}>
                Committed {new Date(c.committed_at).toLocaleDateString()}{c.note ? ` · ${c.note}` : ''}
                {canEdit && <> · <button type="button" className="link small" onClick={() => stop(c)}>Stop checking back</button></>}
              </p>
            </li>
          ))}
        </ul>
      )}
      {res.prices.length > 0 && (
        <>
          <h5>Price changes</h5>
          <ul className="small">
            {res.prices.map((x) => <li key={x.id}><strong>{x.item}</strong>: {x.say}</li>)}
          </ul>
        </>
      )}
      <details className="small">
        <summary>How this is worked out</summary>
        <ul>{res.assumptions.map((a) => <li key={a}>{a}</li>)}</ul>
      </details>
    </section>
  );
}
