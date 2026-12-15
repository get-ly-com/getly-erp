import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Tips and service charge check (migration 6480): tips collected each month against what payroll paid out to staff,
// and whether the split follows hours worked. Owners and admins only; for anyone else, or before 6480 is applied,
// nothing is drawn.

type Person = { employee_id: string; name: string; hours: number; paid: number; fair_share: number | null;
  difference: number | null; flag: 'over' | 'under' | 'no_hours' | null };
type Month = {
  month: string; status: 'no_tips' | 'pending' | 'ok' | 'short' | 'no_payout' | 'over' | 'paid_only';
  currency: string | null; tip_count: number; collected: number; cash: number; card: number; paid_out: number;
  payout_recorded: boolean; shortfall: number; hours_total: number; uneven: boolean; people: Person[];
};
type Check = { currency: string; sentence: string; has_tips: boolean; months: Month[]; service_charge_note: string };

const STATUS: Record<Month['status'], string> = {
  no_tips: 'No tips', pending: 'Not paid out yet', ok: 'Paid out', short: 'Short', no_payout: 'No payout recorded',
  over: 'Paid more than collected', paid_only: 'Paid, none collected',
};
const FLAG: Record<string, string> = { over: 'more than hours suggest', under: 'less than hours suggest', no_hours: 'no hours recorded' };

export default function TipsCheck({ tenant }: { tenant: string }) {
  const [c, setC] = useState<Check | null>(null);

  useEffect(() => {
    let live = true;
    setC(null);
    rpc<Check>('analytics', 'tips_check').then((d) => live && setC(d)).catch(() => live && setC(null));
    return () => { live = false; };
  }, [tenant]);

  if (!c || !c.has_tips) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, c.currency);
  const label = (d: string) => new Date(d + 'T00:00:00').toLocaleDateString(undefined, { month: 'long', year: 'numeric' });
  const bad = (s: Month['status']) => s === 'short' || s === 'no_payout' || s === 'over' || s === 'paid_only';
  const focus = c.months.find((x) => x.uneven && x.people.length);

  return (
    <section className="card stack" id="tips-check" aria-label="Tips check">
      <h2 style={{ margin: 0 }}><NewTag />Tips check</h2>
      <p style={{ margin: 0 }}>{c.sentence}</p>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Month</th><th>Collected</th><th>Paid out</th><th>Difference</th><th>Status</th></tr></thead>
          <tbody>
            {c.months.filter((x) => x.status !== 'no_tips').map((x) => (
              <tr key={x.month}>
                <td>{label(x.month)}</td>
                <td>{m(x.collected)}</td>
                <td>{x.payout_recorded ? m(x.paid_out) : 'None recorded'}</td>
                <td style={{ color: x.shortfall > 0 ? 'var(--danger, #b42318)' : undefined }}>{x.shortfall > 0 ? `${m(x.shortfall)} short` : '-'}</td>
                <td><span style={{ color: bad(x.status) ? 'var(--danger, #b42318)' : undefined }}>{STATUS[x.status]}</span></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {focus && (
        <div className="stack">
          <strong>{label(focus.month)}: split against hours worked</strong>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {focus.people.map((p) => (
              <li key={p.employee_id}>
                {p.name}: paid {m(p.paid)}{p.fair_share != null ? `, hours-based share ${m(p.fair_share)}` : ''} ({p.hours} h)
                {p.flag ? ` - ${FLAG[p.flag]}` : ''}
              </li>
            ))}
          </ul>
        </div>
      )}
      <p className="muted" style={{ margin: 0 }}>
        Paid out means a tip, tronc or service charge earning on a pay run or pay item. {c.service_charge_note}
      </p>
    </section>
  );
}
