import { useEffect, useState } from 'react';
import Link from 'next/link';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Received not billed (migration 6880): goods and services delivered by suppliers with no bill yet, and how much of that
// cost is missing from the books (lines with no stock item are not posted until the bill comes).
// Owners, admins and accountants only; for anyone else, or before 6880 is applied, nothing is drawn.

type Supplier = { vendor_id: string | null; vendor: string; value: number; missing: number; orders: number; oldest_days: number };
type Line = {
  po_id: string; po_number: string; vendor: string; description: string | null; stock: boolean;
  value: number; first_received: string | null; days_old: number | null;
};
type Report = {
  currency: string; month_end: string; total: number; missing: number; accrued: number; sentence: string;
  at_month_end: { total: number; missing: number };
  ages: { d0_30: number; d31_60: number; d61_plus: number };
  orders: number; suppliers_count: number; suppliers: Supplier[]; lines: Line[];
};

export default function ReceivedNotBilled() {
  const [r, setR] = useState<Report | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Report>('analytics', 'received_not_billed').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, []);

  if (!r || Number(r.total) <= 0) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, r.currency);
  const missing = Number(r.missing) > 0;

  return (
    <section className="card stack" id="received-not-billed" aria-label="Received, not billed">
      <span className="muted">Received, not billed</span>
      <strong style={{ fontSize: 28, color: missing ? 'var(--danger, #b42318)' : undefined }}>{m(r.missing)}</strong>
      <span className="muted" style={{ margin: 0 }}>cost missing from the books (services and non-stock lines)</span>
      <p style={{ margin: 0 }}>{r.sentence}</p>
      <p className="muted" style={{ margin: 0 }}>
        All received, not billed {m(r.total)} on {r.orders} order{r.orders === 1 ? '' : 's'} · stock already on account 2150 {m(r.accrued)}
        {' '}· still unbilled from before {r.month_end}: {m(r.at_month_end.total)} ({m(r.at_month_end.missing)} missing)
      </p>
      <p className="muted" style={{ margin: 0 }}>
        Waiting 0-30 days {m(r.ages.d0_30)} · 31-60 days {m(r.ages.d31_60)} · over 60 days {m(r.ages.d61_plus)}
      </p>
      {!!r.suppliers.length && (
        <p className="muted" style={{ margin: 0 }}>
          By supplier: {r.suppliers.slice(0, 5).map((s) => `${s.vendor} ${m(s.value)}${s.missing > 0 ? ` (${m(s.missing)} missing)` : ''}`).join(', ')}
        </p>
      )}
      {!!r.lines.length && (
        <ul style={{ margin: 0, paddingLeft: 18 }}>
          {r.lines.slice(0, 6).map((l, i) => (
            <li key={`${l.po_id}-${i}`}>
              <Link href={`/dashboard/accounting/purchase-orders`}>{l.po_number}</Link> {l.vendor}: {l.description || 'line'} {m(l.value)}
              {l.stock ? ' (stock, on 2150)' : ' (not in the books)'}{l.days_old != null ? `, ${l.days_old} days` : ''}
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}
