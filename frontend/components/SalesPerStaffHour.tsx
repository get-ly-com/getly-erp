import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Sales per staff hour (migration 7020): register sales for each rostered staff hour, last 28 days, by shift, day and location.
// Owners and admins only; hides itself for anyone else, when there is not enough trade or rota to judge, or until 7020 is applied.

type Flag = 'low' | 'high' | 'ok';
type Group = { staff_hours: number; sales: number; shifts: number; per_hour: number | null; index: number | null; flag: Flag };
type Loc = Group & { location: string };
type Band = Group & { shift: string };
type Day = { date: string; dow: number; staff_hours: number; sales: number; per_hour: number | null; index: number | null; flag: Flag };
type Sph = {
  status: 'ok' | 'no_sales' | 'no_rota'; currency: string; from: string; to: string; days: number; sentence: string;
  orders: number; sales: number; staff_hours: number; per_hour: number; not_covered: number;
  thresholds: { low_ratio: number; high_ratio: number; day_low: number; min_hours: number; min_day_hours: number };
  locations: Loc[]; shifts: Band[]; days_list: Day[];
};

const DAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const FLAG_BG: Record<Flag, string> = { low: 'var(--danger-bg, #fee4e2)', high: 'var(--ok-bg, #dcfae6)', ok: 'transparent' };
const FLAG_TEXT: Record<Flag, string> = { low: 'Low', high: 'High', ok: '' };

export default function SalesPerStaffHour({ tenant }: { tenant?: string }) {
  const [p, setP] = useState<Sph | null>(null);
  useEffect(() => {
    let live = true;
    setP(null);
    rpc<Sph>('hr', 'sph7020_sales_per_hour').then((d) => live && setP(d)).catch(() => live && setP(null));
    return () => { live = false; };
  }, [tenant]);

  if (!p || p.status !== 'ok') return null;
  const m = (v: number | null) => (v == null ? '·' : compactMoney(Number(v) || 0, p.currency));
  const th = p.thresholds;
  const groupRows = (label: string, rows: (Group & { name: string })[]) => (
    <div className="table-wrap"><table>
      <thead><tr><th>{label}</th><th className="num">Staff hours</th><th className="num">Sales</th><th className="num">Per staff hour</th><th /></tr></thead>
      <tbody>{rows.map((r) => (
        <tr key={r.name} style={{ background: FLAG_BG[r.flag] }}>
          <td>{r.name}</td><td className="num">{r.staff_hours}</td><td className="num">{m(r.sales)}</td>
          <td className="num"><strong>{m(r.per_hour)}</strong></td>
          <td className="small">{FLAG_TEXT[r.flag]}{r.index != null && r.flag !== 'ok' ? ` (${Math.round(r.index * 100)}%)` : ''}</td>
        </tr>
      ))}</tbody>
    </table></div>
  );

  return (
    <section className="card stack" id="sales-per-hour" aria-label="Sales per staff hour">
      <h3 style={{ margin: 0 }}>Sales per staff hour</h3>
      <strong style={{ fontSize: 28 }}>{m(p.per_hour)}</strong>
      <p style={{ margin: 0 }}>{p.sentence}</p>
      <p className="muted small" style={{ margin: 0 }}>
        Last {p.days} days ({p.from} to {p.to}). Register sales over rostered staff hours (breaks taken off). Low is under {Math.round(th.low_ratio * 100)}% of
        the company figure, high is over {Math.round(th.high_ratio * 100)}% (with {th.min_hours}+ staff hours).
        {p.not_covered > 0 ? ` ${m(p.not_covered)} of sales came in when nobody was rostered.` : ''}
      </p>

      {p.locations.length > 1 && groupRows('Location', p.locations.map((l) => ({ ...l, name: l.location })))}
      {groupRows('Shift', p.shifts.map((s) => ({ ...s, name: s.shift })))}

      <div className="table-wrap"><table>
        <thead><tr><th>Day</th><th className="num">Staff hours</th><th className="num">Sales</th><th className="num">Per staff hour</th></tr></thead>
        <tbody>{[...p.days_list].reverse().filter((d) => d.staff_hours > 0).slice(0, 14).map((d) => (
          <tr key={d.date} style={{ background: FLAG_BG[d.flag] }}>
            <td>{DAYS[d.dow - 1]} {d.date}</td><td className="num">{d.staff_hours}</td><td className="num">{m(d.sales)}</td>
            <td className="num">{m(d.per_hour)}{d.flag === 'low' ? ' · Low' : ''}</td>
          </tr>
        ))}</tbody>
      </table></div>
      <p className="muted small" style={{ margin: 0 }}>
        Last 14 rostered days. A day is low under {Math.round(th.day_low * 100)}% of the company figure with {th.min_day_hours}+ staff hours.
      </p>
    </section>
  );
}
