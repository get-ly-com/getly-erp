import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Month-end cut-off (migration 7460): invoices and bills booked in a different month from their delivery.
// Owners, admins and accountants only; for anyone else, or before 7460 is applied, nothing is drawn.

type Kind = 'sale_early' | 'sale_late' | 'bill_early' | 'bill_late';
type Line = { kind: Kind; doc_id: string; doc_number: string | null; party: string; doc_date: string;
  event_first: string; event_last: string; amount: number; days_apart: number };
type Cutoff = {
  currency: string; month_end: string; locked: boolean; count: number; sentence: string;
  revenue_too_high: number; revenue_too_low: number; cost_too_high: number; cost_too_low: number; profit_effect: number;
  lines: Line[];
};

const WHAT: Record<Kind, string> = {
  sale_early: 'Invoiced before delivery',
  sale_late: 'Delivered, invoiced next month',
  bill_early: 'Billed before goods arrived',
  bill_late: 'Goods arrived, billed next month',
};

export default function MonthEndCutoff({ month }: { month: string }) {
  const [c, setC] = useState<Cutoff | null>(null);

  useEffect(() => {
    let live = true;
    setC(null);
    rpc<Cutoff>('analytics', 'month_end_cutoff', { p_month: `${month}-01` })
      .then((d) => live && setC(d)).catch(() => live && setC(null));
    return () => { live = false; };
  }, [month]);

  if (!c) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, c.currency);

  return (
    <section className="card stack" id="cutoff" aria-label="Month-end cut-off">
      <span className="muted">Month-end cut-off</span>
      <p style={{ margin: 0 }}>{c.sentence}</p>
      {c.count > 0 && (
        <>
          <p className="muted" style={{ margin: 0 }}>
            Revenue too high {m(c.revenue_too_high)} · too low {m(c.revenue_too_low)} · Costs too high {m(c.cost_too_high)} · too low {m(c.cost_too_low)}
          </p>
          <table>
            <thead><tr><th>Document</th><th>Who</th><th>What</th><th>Dated</th><th>Delivered</th><th style={{ textAlign: 'right' }}>Amount</th></tr></thead>
            <tbody>
              {c.lines.slice(0, 10).map((l) => (
                <tr key={l.kind + l.doc_id}>
                  <td>{l.doc_number || '-'}</td>
                  <td>{l.party}</td>
                  <td>{WHAT[l.kind]}</td>
                  <td>{l.doc_date}</td>
                  <td>{l.event_first === l.event_last ? l.event_last : `${l.event_first} to ${l.event_last}`}</td>
                  <td style={{ textAlign: 'right' }}>{m(l.amount)}</td>
                </tr>
              ))}
            </tbody>
          </table>
          {c.lines.length > 10 && <p className="muted" style={{ margin: 0 }}>Showing the 10 largest of {c.count}.</p>}
        </>
      )}
    </section>
  );
}
