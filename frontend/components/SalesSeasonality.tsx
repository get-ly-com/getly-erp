import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Sales seasonality index (migration 6750): per item category, how each calendar month sells against the category's
// own monthly average (100 = average) over up to 24 months, with next month highlighted.
// Owners, admins and accountants only; for anyone else, before 6750 is applied, or without enough history, nothing is drawn.

type Label = 'much_busier' | 'busier' | 'normal' | 'quieter' | 'much_quieter';
type Category = {
  category: string; months_of_data: number; avg_monthly: number; index: number[];
  next_index: number; next_label: Label; next_expected: number;
  peak_month: number; peak_index: number; low_month: number; low_index: number;
};
type Result = {
  currency: string; status: 'ok' | 'not_enough'; next_month: number; next_month_name: string; sentence: string;
  categories: Category[]; learning: { category: string; months_of_data: number; selling_months: number }[];
};

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const WORDS: Record<Label, string> = {
  much_busier: 'Much busier', busier: 'Busier', normal: 'Normal', quieter: 'Quieter', much_quieter: 'Much quieter',
};

function shade(ix: number): string {
  if (ix >= 130) return 'rgba(6, 118, 71, 0.30)';
  if (ix >= 115) return 'rgba(6, 118, 71, 0.14)';
  if (ix <= 70) return 'rgba(180, 35, 24, 0.26)';
  if (ix <= 85) return 'rgba(180, 35, 24, 0.12)';
  return 'transparent';
}

export default function SalesSeasonality({ tenant }: { tenant?: string }) {
  const [r, setR] = useState<Result | null>(null);

  useEffect(() => {
    let live = true;
    setR(null);
    rpc<Result>('analytics', 'sales_seasonality_index').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [tenant]);

  if (!r || r.status !== 'ok' || !r.categories?.length) return null;
  const nm = r.next_month - 1;

  return (
    <section className="card stack" id="seasonality" aria-label="Sales seasonality index">
      <span><NewTag /><span className="muted">Sales seasonality by category</span></span>
      <strong style={{ fontSize: 18 }}>{r.sentence}</strong>
      <div style={{ overflowX: 'auto' }}>
        <table className="table" style={{ width: '100%' }}>
          <caption className="muted" style={{ textAlign: 'left' }}>
            Index 100 = the category&apos;s average month over up to 24 months. {r.next_month_name} is marked.
          </caption>
          <thead>
            <tr>
              <th scope="col">Category</th>
              {MONTHS.map((m, i) => (
                <th key={m} scope="col" className="num" style={i === nm ? { outline: '2px solid currentColor' } : undefined}>{m}</th>
              ))}
              <th scope="col">Next month</th>
            </tr>
          </thead>
          <tbody>
            {r.categories.map((c) => (
              <tr key={c.category}>
                <th scope="row">{c.category}<span className="muted"> · {c.months_of_data} months</span></th>
                {c.index.map((ix, i) => (
                  <td key={i} className="num" style={{ background: shade(ix), fontWeight: i === nm ? 700 : undefined }}>{ix}</td>
                ))}
                <td>
                  <strong>{WORDS[c.next_label]}</strong>
                  <span className="muted"> · about {compactMoney(Number(c.next_expected) || 0, r.currency)}</span>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {!!r.learning.length && (
        <p className="muted" style={{ margin: 0 }}>
          Still learning (needs 12 months and sales in 6 of them): {r.learning.slice(0, 5).map((l) => `${l.category} (${l.months_of_data} months)`).join(', ')}
        </p>
      )}
    </section>
  );
}
