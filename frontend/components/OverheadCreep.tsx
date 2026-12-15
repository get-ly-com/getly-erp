import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Overhead creep (migration 6400): fixed cost accounts that grew faster than sales over the last 12 months against the 12
// before, with the growth gap in money. Owners, admins and accountants only; for anyone else, before 6400 is applied, or when
// nothing is creeping, nothing is drawn.

type Item = {
  account_id: string; code: string; account: string; group: string; status: 'creep' | 'one_off' | 'new';
  last_12m: number; prior_12m: number; growth_pct: number | null; gap: number; why: string;
};
type Creep = {
  status: 'ok' | 'not_enough_history' | 'no_overhead'; currency: string; sentence: string;
  revenue_growth_pct: number; overhead_growth_pct: number | null; overhead_pct_of_sales: number; overhead_pct_of_sales_prior: number;
  creep_gap: number; creep_count: number; new_cost: number; new_count: number; one_off_count: number; items: Item[];
};

export default function OverheadCreep() {
  const [c, setC] = useState<Creep | null>(null);
  const [all, setAll] = useState(false);

  useEffect(() => {
    let live = true;
    rpc<Creep>('analytics', 'overhead_creep').then((d) => live && setC(d)).catch(() => live && setC(null));
    return () => { live = false; };
  }, []);

  if (!c || c.status !== 'ok' || !c.items.length) return null;
  const m = (n: number) => compactMoney(Number(n) || 0, c.currency);
  const creeping = c.items.filter((i) => i.status === 'creep');
  const others = c.items.filter((i) => i.status !== 'creep');
  const shown = all ? c.items : creeping.slice(0, 5);
  const worse = c.overhead_pct_of_sales > c.overhead_pct_of_sales_prior;

  return (
    <div id="overhead-creep">
      <Card title={<><NewTag />Overhead creep</>} aside={<span className="muted small">Last 12 months against the 12 before</span>}>
        <div className="stack" style={{ gap: 8 }}>
          {c.creep_count > 0 && (
            <strong style={{ fontSize: 28, color: 'var(--danger, #b42318)' }}>{m(c.creep_gap)} <span className="muted small" style={{ fontWeight: 400 }}>more than sales growth explains</span></strong>
          )}
          <p style={{ margin: 0 }}>{c.sentence}</p>
          <p className="muted" style={{ margin: 0 }}>
            Sales {c.revenue_growth_pct >= 0 ? 'up' : 'down'} {Math.abs(c.revenue_growth_pct)}%
            {c.overhead_growth_pct != null ? ` · fixed costs ${c.overhead_growth_pct >= 0 ? 'up' : 'down'} ${Math.abs(c.overhead_growth_pct)}%` : ''}
            {` · fixed costs are ${c.overhead_pct_of_sales}% of sales (${c.overhead_pct_of_sales_prior}% the year before${worse ? ', so they are taking a bigger share' : ''})`}
          </p>
          {!!shown.length && (
            <ol style={{ margin: 0, paddingLeft: 20 }}>
              {shown.map((i) => (
                <li key={i.account_id} style={{ marginBottom: 6 }}>
                  <strong style={{ color: i.status === 'creep' ? 'var(--danger, #b42318)' : undefined }}>{i.code} {i.account}</strong>
                  {i.status === 'creep' && <span> {m(i.prior_12m)} to {m(i.last_12m)}, {m(i.gap)} over</span>}
                  <span className="muted small"> {i.why}</span>
                </li>
              ))}
            </ol>
          )}
          {(others.length > 0 || creeping.length > 5) && (
            <p style={{ margin: 0 }}>
              <button type="button" className="button" onClick={() => setAll(!all)}>
                {all ? 'Show only the creeping costs' : `Show ${creeping.length > 5 ? 'all' : 'one-offs and new costs'} (${c.items.length - Math.min(5, creeping.length)} more)`}
              </button>
            </p>
          )}
        </div>
      </Card>
    </div>
  );
}
