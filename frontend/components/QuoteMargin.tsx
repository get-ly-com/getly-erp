import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// What a quote earns before you send it (migration 5352): each line's cost from the item's average cost or last
// purchase price, the profit and margin, and the lowest price that still meets the company's target margin.

type Line = { n: number; description: string | null; quantity: number; unit_price: number; net: number; unit_cost: number | null;
  cost_source: string | null; cost: number | null; profit: number | null; margin_pct: number | null; below_target: boolean; min_price: number | null };
type Margin = { target_pct: number; net: number; known_net: number; cost: number; profit: number; margin_pct: number | null;
  lines_without_cost: number; lines_below_target: number; lines: Line[] };

export default function QuoteMargin({ quoteId }: { quoteId: string }) {
  const [m, setM] = useState<Margin | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState(false);

  const load = useCallback(async () => {
    try { setM(await rpc<Margin>('crm', 'quote_margin', { p_quote: quoteId })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [quoteId]);
  useEffect(() => { load(); }, [load]);

  if (error) return <div className="card"><p className="muted">Margin couldn’t be worked out: {error}</p></div>;
  if (!m || m.lines.length === 0) return null;
  const known = m.lines.length - m.lines_without_cost;
  const low = m.margin_pct !== null && m.margin_pct < m.target_pct;

  return (
    <div className="card stack">
      <div className="row" style={{ justifyContent: 'space-between', alignItems: 'baseline' }}>
        <h3 style={{ margin: 0 }}>What this quote earns</h3>
        <span className="muted">Target margin {m.target_pct}% · <Link href="/dashboard/crm/quote-margins">All quotes</Link></span>
      </div>
      {known === 0 ? (
        <p className="muted">None of these lines is linked to a stock item with a cost, so the margin can’t be worked out. Pick items from your product list to see it.</p>
      ) : (
        <>
          <p>
            <strong className={low ? 'text-danger' : undefined}>{m.margin_pct === null ? '—' : `${m.margin_pct}% margin`}</strong>
            {' '}· profit {money(m.profit)} on {money(m.known_net)} of lines with a known cost
            {m.lines_without_cost > 0 && <span className="muted"> · {m.lines_without_cost} line{m.lines_without_cost === 1 ? '' : 's'} without a cost</span>}
          </p>
          {m.lines_below_target > 0 && (
            <p className="text-danger">{m.lines_below_target} line{m.lines_below_target === 1 ? ' is' : 's are'} below your {m.target_pct}% target. The lowest price that meets it is shown for each.</p>
          )}
          <button className="link" onClick={() => setOpen(!open)}>{open ? 'Hide lines' : 'Show each line'}</button>
          {open && (
            <div className="table-wrap"><table>
              <thead><tr><th>Line</th><th className="num">Price</th><th className="num">Cost each</th><th className="num">Profit</th><th className="num">Margin</th><th className="num">Lowest price for target</th></tr></thead>
              <tbody>{m.lines.map((l) => (
                <tr key={l.n}>
                  <td>{l.description || `Line ${l.n}`}{l.cost_source && <div className="muted small">{l.cost_source}</div>}</td>
                  <td className="num">{money(l.unit_price)}</td>
                  <td className="num">{l.unit_cost === null ? <span className="muted">no cost</span> : money(l.unit_cost)}</td>
                  <td className="num">{l.profit === null ? '—' : money(l.profit)}</td>
                  <td className={`num${l.below_target ? ' text-danger' : ''}`}>{l.margin_pct === null ? '—' : `${l.margin_pct}%`}</td>
                  <td className="num">{l.below_target && l.min_price !== null ? money(l.min_price) : '—'}</td>
                </tr>
              ))}</tbody>
            </table></div>
          )}
        </>
      )}
    </div>
  );
}
