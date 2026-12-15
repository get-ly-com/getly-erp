import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Margin by Salesperson (6820): gross margin per salesperson over the last 90 days, not just sales, and who sells volume at
// thin margin. Owners, admins and accountants only; hides until 6820 is applied, when the person may not see it, or with no sales.

type Person = {
  user_id: string; name: string; lines: number; sales: number; cost: number; margin: number; margin_pct: number | null;
  prev_margin_pct: number | null; sales_share_pct: number; margin_share_pct: number | null; costed_share_pct: number;
  below_cost_lines: number; below_cost_loss: number; thin: boolean; gap_pts: number | null;
};
type Report = {
  status: 'no_sales' | 'no_cost' | 'thin' | 'ok'; currency: string; days: number; sales: number; margin: number;
  team_margin_pct: number | null; costed_share_pct: number; people: Person[]; sentence: string;
};

const SHOWN = 8;
const pct = (v: number | null) => (v == null ? '—' : `${v}%`);

export default function RepMargin() {
  const [r, setR] = useState<Report | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Report>('analytics', 'rpm6820_report').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, []);

  if (!r || r.status === 'no_sales') return null;
  const m = (v: number) => money(Number(v) || 0, r.currency);

  return (
    <section className="card stack" id="rep-margin" aria-label="Margin by salesperson">
      <span className="muted">Margin by salesperson · last {r.days} days</span>
      <p style={{ margin: 0, color: r.status === 'thin' ? 'var(--danger, #b42318)' : undefined }}>{r.sentence}</p>
      <p className="muted" style={{ margin: 0 }}>
        Sales {m(r.sales)} · margin {m(r.margin)} · team margin {pct(r.team_margin_pct)}
        {r.costed_share_pct < 100 ? ` · ${r.costed_share_pct}% of sales have a product cost` : ''}
      </p>
      {r.status !== 'no_cost' && (
        <div style={{ overflowX: 'auto' }}>
          <table>
            <thead>
              <tr>
                <th scope="col">Salesperson</th><th scope="col">Sales</th><th scope="col">Share of sales</th>
                <th scope="col">Margin</th><th scope="col">Margin %</th><th scope="col">Share of margin</th><th scope="col">Before</th>
              </tr>
            </thead>
            <tbody>
              {r.people.slice(0, SHOWN).map((p) => (
                <tr key={p.user_id}>
                  <td>
                    {p.name}
                    {p.thin && <span className="badge" style={{ marginLeft: 6 }}>Thin margin</span>}
                    {p.below_cost_lines > 0 && <span className="muted"> · {p.below_cost_lines} below cost</span>}
                  </td>
                  <td>{m(p.sales)}</td>
                  <td>{p.sales_share_pct}%</td>
                  <td>{m(p.margin)}</td>
                  <td style={{ color: p.thin ? 'var(--danger, #b42318)' : undefined }}>{pct(p.margin_pct)}</td>
                  <td>{pct(p.margin_share_pct)}</td>
                  <td className="muted">{pct(p.prev_margin_pct)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <p className="muted" style={{ margin: 0 }}>
        Till, shop and van sales by the person who made them, at each product&apos;s average cost. Office invoices have no salesperson.
      </p>
    </section>
  );
}
