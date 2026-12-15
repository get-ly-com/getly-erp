import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Returns not sent back (migration 7410): returns to supplier raised as drafts whose goods are still on the shelf.
// Read only. For anyone without purchasing access, or before 7410 is applied, nothing is drawn.

type Item = {
  id: string; ref: string; vendor: string; bill_number: string; location: string; days: number; units: number;
  credit: number; short_lines: number; stage: 'recent' | 'waiting' | 'stuck'; note: string | null;
};
type Report = {
  currency: string; waiting_after_days: number; stuck_after_days: number; sentence: string;
  totals: { count: number; credit: number; late_count: number; late_credit: number; short_count: number; oldest_days: number };
  items: Item[];
};

const SHOWN = 6;

export default function ReturnsNotSentBack({ refreshKey }: { refreshKey?: unknown }) {
  const [r, setR] = useState<Report | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Report>('inventory', 'returns_not_sent_back').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [refreshKey]);

  if (!r || r.totals.count === 0) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, r.currency);
  const rows = r.items.slice(0, SHOWN); // already sorted by days waiting, longest first

  return (
    <section className="card stack" id="not-sent-back" aria-label="Returns not sent back">
      <span className="muted">Returns not sent back</span>
      <strong style={{ fontSize: 28, color: r.totals.late_count > 0 ? 'var(--danger, #b42318)' : undefined }}>{m(r.totals.credit)} of credit on the shelf</strong>
      <p style={{ margin: 0 }}>{r.sentence}</p>
      <table className="table" aria-label="Returns still in stock">
        <thead><tr><th>Return</th><th>Supplier</th><th>Where</th><th>Waiting</th><th style={{ textAlign: 'right' }}>Credit</th></tr></thead>
        <tbody>
          {rows.map((i) => (
            <tr key={i.id} title={i.note || undefined}>
              <td>{i.ref} <span className="muted">({i.bill_number})</span>{i.note && <div className="muted" style={{ fontSize: 12 }}>{i.note}</div>}</td>
              <td>{i.vendor}</td>
              <td>{i.location}</td>
              <td style={{ color: i.stage === 'stuck' ? 'var(--danger, #b42318)' : undefined }}>
                {i.days} day{i.days === 1 ? '' : 's'}{i.stage === 'recent' ? ' (recent)' : ''}
              </td>
              <td style={{ textAlign: 'right' }}>{m(i.credit)}</td>
            </tr>
          ))}
        </tbody>
      </table>
      <p className="muted" style={{ margin: 0 }}>
        A return counts as waiting after {r.waiting_after_days} days and stuck after {r.stuck_after_days}. Ship it below to take the stock out and book the credit; once shipped, the credit note is followed on AP Aging.
      </p>
    </section>
  );
}
