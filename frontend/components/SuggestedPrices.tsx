import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { confirmDialog } from '@/components/ConfirmDialog';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Suggested prices on the Pricing page (migration 5201, analytics.price_advice): what to charge next for each
// item, from cost catch-up, the margin floor and how sales answered earlier price moves, with the reasons.
// The leakage report above counts money already given away; this is the forward-looking part.
// Owners and admins can apply a price (logged by analytics.price_apply). Hides until 5201 is applied.

type Advice = {
  id: string; name: string; sku: string | null; list: number; cost_now: number | null; margin_now: number | null;
  suggested: number; change_pct: number; capped: boolean; gain_year: number | null; elasticity: number | null; why: string[];
};
type Result = {
  currency: string; enough_data: boolean; target_margin: number; target_source: string; items: Advice[];
  gain_year: number; sim_price_pct: number; assumptions: string[]; note: string;
};

export default function SuggestedPrices({ canApply }: { canApply: boolean }) {
  const [data, setData] = useState<Result | null>(null);
  const [hidden, setHidden] = useState(false);
  const [target, setTarget] = useState('');
  const [busy, setBusy] = useState<string | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async (t: string) => {
    try {
      setData(await rpc<Result>('analytics', 'price_advice', { p_target_margin: t.trim() === '' ? null : Number(t) }));
      setError('');
    } catch (err: any) {
      if (t.trim() === '') setHidden(true); else setError(err.message); // first load failing: not applied or not allowed
    }
  }, []);

  useEffect(() => {
    const h = setTimeout(() => load(target), target ? 400 : 0);
    return () => clearTimeout(h);
  }, [target, load]);

  if (hidden || !data || !data.enough_data) return null;
  const cur = (v: number | null | undefined) => money(v ?? 0, data.currency, 2);

  const apply = async (a: Advice) => {
    const ok = await confirmDialog(`Change the list price of ${a.name} from ${cur(a.list)} to ${cur(a.suggested)}? New invoices will use it, and the change is logged.`);
    if (!ok) return;
    setBusy(a.id);
    try {
      await rpc('analytics', 'price_apply', { p_item: a.id, p_price: a.suggested, p_reason: 'Suggested prices' });
      toast.success('Price changed');
      await load(target);
    } catch (err: any) { toast.error('The price wasn’t changed', { detail: err.message }); }
    setBusy(null);
  };

  return (
    <Card title="Suggested prices" aside={<strong>{cur(data.gain_year)} a year</strong>}>
      <p className="muted small" style={{ marginTop: 0 }}>
        What to charge next, from what each item costs you now, the margin you aim for, and how your sales answered earlier price changes.
        Prices only change when you apply them.
      </p>
      <div className="form-grid no-print" style={{ alignItems: 'end' }}>
        <label>Target margin %
          <input type="number" inputMode="decimal" min={0} max={94} value={target} placeholder={String(Math.round(data.target_margin * 100))}
            onChange={(e) => setTarget(e.target.value)} />
        </label>
        {data.sim_price_pct > 0 && (
          <div className="form-actions" style={{ margin: 0 }}>
            <Link className="btn ghost" href={`/dashboard/analytics/forecast?price_pct=${data.sim_price_pct}#simulator`}>
              Test them all in the simulator ({data.sim_price_pct}% on sales)
            </Link>
          </div>
        )}
      </div>
      {error && <p className="small" role="alert">{error}</p>}

      {data.items.length === 0 ? (
        <p className="small">No item is behind its costs or clearly under the {Math.round(data.target_margin * 100)}% target margin.</p>
      ) : (
        <div style={{ overflowX: 'auto' }}>
          <table className="table">
            <thead><tr><th>Item</th><th style={{ textAlign: 'right' }}>List price</th><th style={{ textAlign: 'right' }}>Cost now</th><th style={{ textAlign: 'right' }}>Suggested</th><th style={{ textAlign: 'right' }}>Extra a year</th><th>Why</th><th className="no-print" /></tr></thead>
            <tbody>
              {data.items.map((a) => (
                <tr key={a.id}>
                  <td>{a.name}{a.sku && <span className="muted small"> {a.sku}</span>}</td>
                  <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}>{cur(a.list)}</td>
                  <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}>{a.cost_now !== null ? cur(a.cost_now) : '-'}
                    {a.margin_now !== null && <span className="muted small"> ({Math.round(a.margin_now * 100)}%)</span>}</td>
                  <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}><b>{cur(a.suggested)}</b> <span className="muted small">+{a.change_pct}%</span></td>
                  <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}>{a.gain_year !== null ? cur(a.gain_year) : '-'}</td>
                  <td className="small"><ul style={{ margin: 0, paddingLeft: 16 }}>{a.why.map((w) => <li key={w}>{w}</li>)}</ul></td>
                  <td className="no-print">
                    {canApply && <button type="button" className="small" disabled={busy === a.id} onClick={() => apply(a)}>Apply</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <details>
        <summary className="small">How these are worked out</summary>
        <ol className="small">{data.assumptions.map((x) => <li key={x}>{x}</li>)}</ol>
        <p className="muted small">{data.note}</p>
      </details>
    </Card>
  );
}
