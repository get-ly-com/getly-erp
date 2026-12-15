import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Missing receipts (migration 7130): card charges and expense claims with no receipt, by person and age.
// Owners, admins and accountants only; for anyone else, or before 7130 is applied, nothing is drawn.

type Band = { band: string; count: number; amount: number };
type Person = { employee_id: string | null; person: string; count: number; amount: number; cards: number; claims: number; oldest_days: number };
type Item = { kind: 'card' | 'claim'; id: string; ref: string; person: string; merchant: string; date: string; amount: number; age_days: number };
type Report = {
  currency: string; count: number; amount: number; card_count: number; claim_count: number;
  over_30_count: number; over_30_amount: number; by_age: Band[]; by_person: Person[]; items: Item[];
};

export default function MissingReceipts() {
  const [r, setR] = useState<Report | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Report>('analytics', 'missing_receipts').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, []);

  if (!r || !r.count) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, r.currency);

  return (
    <section className="card stack" id="missing-receipts" aria-label="Missing receipts" style={{ marginBottom: 16 }}>
      <span className="muted">Missing receipts</span>
      <strong style={{ fontSize: 24, color: r.over_30_count ? 'var(--danger, #b42318)' : undefined }}>
        {r.count} without a receipt · {m(r.amount)}
      </strong>
      <p className="muted" style={{ margin: 0 }}>
        {r.card_count} card charge{r.card_count === 1 ? '' : 's'} and {r.claim_count} expense claim{r.claim_count === 1 ? '' : 's'} in the last 180 days
        {r.over_30_count ? ` · ${r.over_30_count} older than 30 days (${m(r.over_30_amount)})` : ''}
      </p>
      <p style={{ margin: 0 }}>
        By age: {r.by_age.map((b) => `${b.band} days ${b.count} (${m(b.amount)})`).join(' · ')}
      </p>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Person</th><th className="num">Card charges</th><th className="num">Claims</th><th className="num">Amount</th><th className="num">Oldest</th></tr></thead>
          <tbody>
            {r.by_person.slice(0, 10).map((p) => (
              <tr key={p.employee_id || p.person}>
                <td>{p.person}</td><td className="num">{p.cards}</td><td className="num">{p.claims}</td>
                <td className="num">{m(p.amount)}</td><td className="num">{p.oldest_days} days</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {!!r.items.length && (
        <p className="muted" style={{ margin: 0 }}>
          Oldest: {r.items.slice(0, 3).map((i) => `${i.merchant} ${m(i.amount)} (${i.person}, ${i.age_days} days)`).join(', ')}
        </p>
      )}
    </section>
  );
}
