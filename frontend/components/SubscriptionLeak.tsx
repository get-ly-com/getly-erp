import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Subscription leak (6260): the software and service subscriptions the company pays for, found in supplier bills,
// expenses and company card charges. Shows price rises, two tools doing the same job, charges that stopped and
// anything that looks personal, with the yearly cost. Owners, admins and accountants only; for anyone else, or before
// 6260 is applied, nothing is drawn. Cancel / keep choices live in the recurring spend audit (5640), not here.

type Item = {
  key: string; label: string; kind: string | null; sources: string[]; cadence: string; count: number;
  first_seen: string; last_seen: string; next_expected: string; first_amount: number; last_amount: number; prev_amount: number;
  per_year: number; last_step_pct: number | null; since_first_pct: number | null; rise_per_year: number;
  active: boolean; price_rise: boolean; looks_personal: boolean;
};
type Dup = { kind: string; count: number; total_per_year: number; save_per_year: number; items: { label: string; per_year: number }[] };
type View = {
  base: string; items: Item[]; duplicates: Dup[];
  summary: {
    subscriptions: number; per_year: number; price_rises: number; rise_per_year: number; duplicate_groups: number;
    duplicate_save_per_year: number; stopped: number; stopped_per_year: number; personal: number;
  };
};

const SOURCE: Record<string, string> = { bill: 'supplier bills', expense: 'expenses', card: 'company card' };

export default function SubscriptionLeak({ tenant }: { tenant: string }) {
  const [v, setV] = useState<View | null>(null);
  const [showStopped, setShowStopped] = useState(false);

  useEffect(() => {
    let live = true;
    setV(null);
    rpc<View>('analytics', 'subscription_leak').then((d) => live && setV(d)).catch(() => live && setV(null));
    return () => { live = false; };
  }, [tenant]);

  if (!v || (v.summary.subscriptions === 0 && v.summary.stopped === 0)) return null;
  const s = v.summary;
  const m = (n: number) => money(n, v.base);
  const active = v.items.filter((i) => i.active);
  const stopped = v.items.filter((i) => !i.active);
  const row = (i: Item) => (
    <tr key={i.key}>
      <td>
        <b>{i.label}</b>
        <div className="small muted">{i.kind ? `${i.kind} · ` : ''}{i.sources.map((x) => SOURCE[x] ?? x).join(', ')} · {i.count} charges since {formatDate(i.first_seen)}</div>
        {i.looks_personal && <div className="small" style={{ color: 'var(--bad)' }}>Looks personal, not a business cost</div>}
      </td>
      <td className="small">{i.cadence}</td>
      <td className="num">{m(i.last_amount)}</td>
      <td className="num"><b>{m(i.per_year)}</b></td>
      <td className="small" style={{ color: i.price_rise ? 'var(--bad)' : undefined }}>
        {i.last_step_pct == null || i.last_step_pct === 0 ? '—' : `${i.last_step_pct > 0 ? '+' : ''}${i.last_step_pct}%`}
        {i.price_rise && <span className="muted"> (was {m(i.prev_amount)})</span>}
      </td>
      <td className="small">{i.active ? formatDate(i.next_expected) : <span className="muted">Last charged {formatDate(i.last_seen)}</span>}</td>
    </tr>
  );
  const head = <thead><tr><th>Subscription</th><th>How often</th><th>Latest</th><th>A year</th><th>Last change</th><th>Next charge</th></tr></thead>;

  return (
    <div id="subscription-leak">
      <Card title={<><NewTag />Subscriptions</>} aside={<span className="muted small">{s.subscriptions ? `${m(s.per_year)} a year across ${s.subscriptions}` : 'None being charged now'}</span>}>
        <p className="muted" style={{ marginTop: 0 }}>
          Software and services charged every month, quarter or year, from supplier bills, expenses and company cards. Check what each one is still used for.
        </p>
        {(s.price_rises > 0 || s.duplicate_groups > 0 || s.personal > 0) && (
          <ul className="small" style={{ marginTop: 0 }}>
            {s.price_rises > 0 && <li><b>{s.price_rises}</b> went up in price on the latest charge, about {m(s.rise_per_year)} a year more.</li>}
            {v.duplicates.map((d) => (
              <li key={d.kind}>
                <b>{d.kind}:</b> you pay for {d.items.map((x) => `${x.label} (${m(x.per_year)})`).join(' and ')}. Keeping only the dearest would save {m(d.save_per_year)} a year.
              </li>
            ))}
            {s.personal > 0 && <li><b>{s.personal}</b> {s.personal === 1 ? 'looks' : 'look'} personal (streaming or entertainment).</li>}
          </ul>
        )}
        {active.length > 0 && <div className="table-wrap"><table>{head}<tbody>{active.map(row)}</tbody></table></div>}
        {stopped.length > 0 && (
          <>
            <button type="button" className="ghost small" onClick={() => setShowStopped(!showStopped)}>
              {showStopped ? 'Hide ones no longer charged' : `No longer charged (${stopped.length}, ${m(s.stopped_per_year)} a year)`}
            </button>
            {showStopped && <div className="table-wrap"><table>{head}<tbody>{stopped.map(row)}</tbody></table></div>}
          </>
        )}
      </Card>
    </div>
  );
}
