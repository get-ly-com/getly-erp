import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Supplier credit note chaser (migration 6570): goods sent back, or bills rejected as wrong, with no credit note yet.
// Owners, admins and accountants only; for anyone else, or before 6570 is applied, nothing is drawn.

type Item = {
  kind: 'returned' | 'disputed'; ref: string; vendor: string; bill_id: string; bill_number: string; bill_status: string;
  since: string; days: number; base_amount: number; stage: 'recent' | 'chase' | 'overdue'; note: string | null;
};
type Chaser = {
  currency: string; chase_after_days: number; sentence: string;
  totals: { returned_count: number; waiting: number; disputed_count: number; in_dispute: number; to_chase_count: number; to_chase_amount: number; oldest_days: number };
  vendors: { vendor: string; returns_waiting: number; waiting: number; disputed_bills: number; in_dispute: number; oldest_days: number }[];
  items: Item[];
};

const SHOWN = 6;

export default function SupplierCreditChaser({ tenant }: { tenant: string }) {
  const [c, setC] = useState<Chaser | null>(null);

  useEffect(() => {
    let live = true;
    setC(null);
    rpc<Chaser>('analytics', 'supplier_credit_chaser').then((d) => live && setC(d)).catch(() => live && setC(null));
    return () => { live = false; };
  }, [tenant]);

  if (!c || (c.totals.returned_count === 0 && c.totals.disputed_count === 0)) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, c.currency);
  const late = c.totals.to_chase_count > 0;
  const rows = c.items.slice(0, SHOWN); // already sorted by days waiting, longest first

  return (
    <section className="card stack" id="credit-chaser" aria-label="Supplier credit notes to chase">
      <span><NewTag /><span className="muted">Supplier credit notes to chase</span></span>
      <strong style={{ fontSize: 28, color: late ? 'var(--danger, #b42318)' : undefined }}>{m(c.totals.waiting)} waiting</strong>
      <p style={{ margin: 0 }}>{c.sentence}</p>
      {!!rows.length && (
        <table className="table" aria-label="Missing credit notes">
          <thead><tr><th>Supplier</th><th>What</th><th>Waiting</th><th style={{ textAlign: 'right' }}>Amount</th></tr></thead>
          <tbody>
            {rows.map((i) => (
              <tr key={`${i.kind}-${i.ref}-${i.bill_id}`} title={i.note || undefined}>
                <td>{i.vendor}</td>
                <td>
                  <Link href={i.kind === 'returned' ? '/dashboard/inventory/supplier-returns' : '/dashboard/accounting/bill-approvals'}>
                    {i.kind === 'returned' ? `Return ${i.ref}` : `Rejected bill ${i.bill_number}`}
                  </Link>
                </td>
                <td style={{ color: i.stage === 'overdue' ? 'var(--danger, #b42318)' : undefined }}>
                  {i.days} day{i.days === 1 ? '' : 's'}{i.stage === 'recent' ? ' (recent)' : ''}
                </td>
                <td style={{ textAlign: 'right' }}>{m(i.base_amount)}{i.kind === 'disputed' ? ' in question' : ''}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      <p className="muted" style={{ margin: 0 }}>
        Returns count as waiting after {c.chase_after_days} days with no credit note. Rejected bills show the unpaid balance and are not added to the money waiting.
      </p>
    </section>
  );
}
