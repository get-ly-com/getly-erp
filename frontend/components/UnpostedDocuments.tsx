import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Unposted documents (migration 7340): draft invoices, draft bills and overdue recurring journals left 7+ days.
// Owners, admins and accountants only; for anyone else, before 7340 is applied, or when nothing is waiting, nothing is drawn.

type Item = {
  kind: 'invoice' | 'bill' | 'journal'; id: string; ref: string; party: string | null; doc_date: string | null;
  days_old: number; amount: number; locked: boolean; approval: string | null; problem: string | null; link: string;
};
type View = {
  currency: string; sentence: string;
  totals: { count: number; locked: number; oldest_days: number | null; over_30: number };
  items: Item[];
};

const KIND = { invoice: 'Invoice', bill: 'Bill', journal: 'Recurring journal' } as const;

export default function UnpostedDocuments() {
  const [v, setV] = useState<View | null>(null);

  useEffect(() => {
    let live = true;
    rpc<View>('accounting', 'up7340_unposted').then((d) => live && setV(d)).catch(() => live && setV(null));
    return () => { live = false; };
  }, []);

  if (!v || !v.totals || !v.totals.count) return null;
  const m = (x: number) => compactMoney(Number(x) || 0, v.currency);

  return (
    <section className="card stack" id="unposted" aria-label="Unposted documents">
      <span className="muted">Unposted documents</span>
      <strong style={{ fontSize: 28, color: v.totals.locked ? 'var(--danger, #b42318)' : undefined }}>{v.totals.count} waiting</strong>
      <p style={{ margin: 0 }}>{v.sentence}</p>
      <table className="table">
        <thead><tr><th>Type</th><th>Document</th><th>Who</th><th>Days</th><th>Amount</th><th>Note</th></tr></thead>
        <tbody>
          {v.items.slice(0, 10).map((i) => (
            <tr key={`${i.kind}-${i.id}`}>
              <td>{KIND[i.kind]}</td>
              <td><Link href={i.link}>{i.ref}</Link></td>
              <td>{i.party ?? ''}</td>
              <td>{i.days_old}</td>
              <td>{m(i.amount)}</td>
              <td className="muted">
                {[i.locked ? 'Dated in a locked month' : '', i.approval === 'pending' ? 'Waiting for approval' : i.approval === 'rejected' ? 'Approval rejected' : '', i.problem ?? '']
                  .filter(Boolean).join(' · ')}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
      {v.items.length > 10 && <p className="muted" style={{ margin: 0 }}>And {v.items.length - 10} more.</p>}
    </section>
  );
}
