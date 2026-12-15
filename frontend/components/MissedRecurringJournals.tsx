import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Missed recurring journals (migration 7190): recurring journals, accruals, prepayment releases and depreciation that should
// have been posted by today and were not, plus what is still due this month. Owners, admins and accountants only; for
// anyone else, or before 7190 is applied, nothing is drawn. Read only: Self-closing books above posts them.

type Item = {
  kind: 'recurring' | 'accrual' | 'prepayment' | 'depreciation'; name: string; due_date: string;
  status: 'missed' | 'due'; days_late: number; periods: number; amount: number; problem: string | null; link: string;
};
type Missed = {
  currency: string; missed_count: number; due_count: number; missed_amount: number; due_amount: number;
  sentence: string; items: Item[];
};

const KIND: Record<Item['kind'], string> = {
  recurring: 'Recurring journal', accrual: 'Accrual', prepayment: 'Prepayment release', depreciation: 'Depreciation',
};
const day = (iso: string) => new Date(`${iso}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });

export default function MissedRecurringJournals() {
  const [w, setW] = useState<Missed | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Missed>('analytics', 'missed_recurring_journals').then((d) => live && setW(d)).catch(() => live && setW(null));
    return () => { live = false; };
  }, []);

  if (!w || (!w.missed_count && !w.due_count)) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, w.currency);

  return (
    <section className="card stack" id="missed-recurring" aria-label="Missed recurring journals">
      <h2 style={{ margin: 0 }}>Missed recurring journals</h2>
      <p style={{ margin: 0 }}>{w.sentence}</p>
      <p className="muted" style={{ margin: 0 }}>
        {w.missed_count > 0 && `${m(w.missed_amount)} not posted. `}
        {w.due_count > 0 && `${m(w.due_amount)} still due this month.`}
      </p>
      <table aria-label="Recurring journals not posted">
        <thead><tr><th>What</th><th>Due</th><th>Months</th><th style={{ textAlign: 'right' }}>Amount</th><th>Status</th></tr></thead>
        <tbody>
          {w.items.map((i) => (
            <tr key={`${i.kind}-${i.name}-${i.due_date}`}>
              <td><a href={i.link}>{KIND[i.kind]}: {i.name}</a>{i.problem ? <div className="muted">{i.problem}</div> : null}</td>
              <td>{day(i.due_date)}</td>
              <td>{i.periods}</td>
              <td style={{ textAlign: 'right' }}>{m(i.amount)}</td>
              <td style={{ color: i.status === 'missed' ? 'var(--danger, #b42318)' : undefined }}>
                {i.status === 'missed' ? `Missed, ${i.days_late} day${i.days_late === 1 ? '' : 's'} late` : 'Due this month'}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </section>
  );
}
