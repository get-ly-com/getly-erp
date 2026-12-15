import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Sales Mix Shift (migration 7350): is the share of high- vs low-margin items moving, and what it does to the margin.
// Owners, admins and accountants only; for anyone else, or before 7350 is applied, nothing is drawn.

type Band = { band: 'high' | 'middle' | 'low'; share_before: number; share_now: number; margin_pct: number; items: number };
type Mover = { item: string; band: Band['band']; share_before: number; share_now: number; margin_pct: number; effect_pts: number };
type Mix = {
  currency: string; status: 'not_enough' | 'steady' | 'worse' | 'better'; sentence: string;
  margin_now_pct: number | null; margin_before_pct: number | null; mix_effect_pts: number; rate_effect_pts: number;
  mix_effect_money: number; not_costed_pct: number | null; bands: Band[]; movers: Mover[];
};

const BAND_LABEL: Record<Band['band'], string> = { high: 'High margin', middle: 'Middle', low: 'Low margin' };

export default function SalesMixShift() {
  const [m, setM] = useState<Mix | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Mix>('analytics', 'smx7350_sales_mix').then((d) => live && setM(d)).catch(() => live && setM(null));
    return () => { live = false; };
  }, []);

  if (!m || m.status === 'not_enough') return null;
  const bad = m.status === 'worse';
  const pts = (v: number) => `${v > 0 ? '+' : ''}${Number(v).toFixed(1)} pts`;

  return (
    <section className="card stack" id="sales-mix" aria-label="Sales mix shift">
      <span className="muted">Sales mix shift, last 90 days against the 90 before</span>
      <strong style={{ fontSize: 24, color: bad ? 'var(--danger, #b42318)' : undefined }}>
        Mix effect {pts(m.mix_effect_pts)} ({compactMoney(Number(m.mix_effect_money) || 0, m.currency)})
      </strong>
      <p style={{ margin: 0 }}>{m.sentence}</p>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Items</th><th>Margin</th><th>Share before</th><th>Share now</th></tr></thead>
          <tbody>
            {m.bands.map((b) => (
              <tr key={b.band}>
                <td>{BAND_LABEL[b.band]} ({b.items})</td><td>{b.margin_pct}%</td><td>{b.share_before}%</td><td>{b.share_now}%</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {!!m.movers.length && (
        <p className="muted" style={{ margin: 0 }}>
          Biggest moves: {m.movers.slice(0, 4).map((x) => `${x.item} ${x.share_before}% to ${x.share_now}% (${x.margin_pct}% margin)`).join(', ')}
        </p>
      )}
      <p className="muted" style={{ margin: 0 }}>
        Price and cost changes on the same items moved the margin {pts(m.rate_effect_pts)}.
        {m.not_costed_pct ? ` ${m.not_costed_pct}% of item sales have no cost and are left out.` : ''}
      </p>
    </section>
  );
}
