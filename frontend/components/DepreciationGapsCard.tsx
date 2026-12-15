import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Depreciation gaps (migration 7290): fixed assets with no depreciation for a month that is already closed. Owners, admins
// and accountants only; for anyone else, when there are no gaps, or before 7290 is applied, nothing is drawn.

type Asset = { asset_id: string; name: string; status: string; months: string[]; missing: number; amount: number };
type Result = { currency: string; gap_count: number; asset_count: number; amount: number; sentence: string; assets: Asset[] };

const mon = (d: string) => new Date(`${d}T00:00:00`).toLocaleDateString(undefined, { month: 'short', year: 'numeric' });

export default function DepreciationGapsCard({ tenant = '' }: { tenant?: string }) {
  const [r, setR] = useState<Result | null>(null);

  useEffect(() => {
    let live = true;
    setR(null);
    rpc<Result>('analytics', 'depreciation_gaps').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [tenant]);

  if (!r || !r.gap_count) return null;

  return (
    <section className="card stack" id="depreciation-gaps" aria-label="Depreciation missing from closed months">
      <span className="muted">Depreciation gaps</span>
      <strong style={{ color: 'var(--danger, #b42318)' }}>
        {r.gap_count} closed month{r.gap_count === 1 ? '' : 's'} without depreciation, about {money(Number(r.amount))}
      </strong>
      <p style={{ margin: 0 }}>{r.sentence}</p>
      <div style={{ overflowX: 'auto' }}>
        <table>
          <thead><tr><th>Asset</th><th>Missing months</th><th className="num">Amount</th></tr></thead>
          <tbody>
            {r.assets.map((a) => (
              <tr key={a.asset_id}>
                <td>{a.name}{a.status === 'disposed' ? ' (disposed)' : ''}</td>
                <td>{a.months.slice(0, 6).map(mon).join(', ')}{a.months.length > 6 ? ` and ${a.months.length - 6} more` : ''}</td>
                <td className="num">{money(Number(a.amount))}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="muted" style={{ margin: 0 }}>Reopen the month to post the missing depreciation, or book it as a catch-up in the current month.</p>
    </section>
  );
}
