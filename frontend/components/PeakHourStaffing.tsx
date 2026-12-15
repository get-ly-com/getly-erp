import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Peak hour staffing (migration 6080): sales by weekday and hour against people rostered, last 8 weeks.
// Owners and admins only; hides itself for anyone else, when there is not enough trade or rota to judge,
// or until 6080 is applied.

type Cell = { dow: number; hour: number; sales: number; orders: number; staff: number; per_staff: number | null; index: number | null; flag: 'under' | 'over' | 'ok' };
type Block = { dow: number; from: number; to: number; hours: number; avg_sales: number; avg_staff: number; short_by?: number; spare?: number };
type Move = { text: string; people: number; hours: number };
type Peak = {
  status: 'ok' | 'no_sales' | 'no_rota'; currency: string; from: string; to: string; weeks: number; sentence: string;
  avg_sales_per_staff_hour: number; thresholds: { under_ratio: number; over_ratio: number; min_orders: number };
  cells: Cell[]; under: Block[]; over: Block[]; moves: Move[]; summary: { under_hours: number; over_hours: number };
};

const DAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const hh = (h: number) => `${String(h % 24).padStart(2, '0')}:00`;
const range = (b: Block) => `${DAYS[b.dow - 1]} ${hh(b.from)} to ${hh(b.to)}`;
const FLAG_BG = { under: 'var(--danger-bg, #fee4e2)', over: 'var(--warn-bg, #fef0c7)', ok: 'transparent' } as const;

export default function PeakHourStaffing({ tenant }: { tenant?: string }) {
  const [p, setP] = useState<Peak | null>(null);
  useEffect(() => {
    let live = true;
    setP(null);
    rpc<Peak>('hr', 'peak_staff').then((d) => live && setP(d)).catch(() => live && setP(null));
    return () => { live = false; };
  }, [tenant]);

  if (!p || p.status !== 'ok' || p.cells.length === 0) return null;

  const m = (v: number) => compactMoney(Number(v) || 0, p.currency);
  const byKey = new Map(p.cells.map((c) => [`${c.dow}:${c.hour}`, c]));
  const hours = Array.from(new Set(p.cells.map((c) => c.hour))).sort((a, b) => a - b);
  const first = hours[0];
  const last = hours[hours.length - 1];
  const rows = Array.from({ length: last - first + 1 }, (_, i) => first + i);
  const th = p.thresholds;

  return (
    <section className="card stack" id="peak-staff" aria-label="Peak hour staffing">
      <h3 style={{ margin: 0 }}><NewTag />Peak hour staffing</h3>
      <p style={{ margin: 0 }}>{p.sentence}</p>
      <p className="muted small" style={{ margin: 0 }}>
        Average of the last {p.weeks} weeks ({p.from} to {p.to}). Sales are register sales; people are rostered shifts. The company averages {m(p.avg_sales_per_staff_hour)} of sales per staff hour.
        Short means {th.under_ratio} times that or more (or nobody rostered); spare means {th.over_ratio} times or less with two or more people.
      </p>

      <div className="table-wrap"><table>
        <thead><tr><th>Hour</th>{DAYS.map((d) => <th key={d} className="num">{d}</th>)}</tr></thead>
        <tbody>{rows.map((h) => (
          <tr key={h}>
            <td>{hh(h)}</td>
            {DAYS.map((_, i) => {
              const c = byKey.get(`${i + 1}:${h}`);
              if (!c) return <td key={i} className="num muted">·</td>;
              return (
                <td key={i} className="num small" style={{ background: FLAG_BG[c.flag] }}
                  title={`${DAYS[i]} ${hh(h)}: ${m(c.sales)} sales an hour, ${c.orders} orders, ${c.staff} people rostered${c.per_staff != null ? `, ${m(c.per_staff)} per person` : ''}`}>
                  {m(c.sales)}<span className="muted"> / {c.staff}</span>
                </td>
              );
            })}
          </tr>
        ))}</tbody>
      </table></div>
      <p className="muted small" style={{ margin: 0 }}>
        Each box: sales an hour / people rostered. Red is short of people, amber has spare people.
      </p>

      {(p.under.length > 0 || p.over.length > 0) && (
        <div className="table-wrap"><table>
          <thead><tr><th>Hours</th><th>Status</th><th className="num">Sales an hour</th><th className="num">People</th></tr></thead>
          <tbody>
            {p.under.map((b) => (
              <tr key={`u${b.dow}${b.from}`}>
                <td>{range(b)}</td>
                <td><b className="text-danger">Short{b.short_by ? ` by ${b.short_by}` : ''}</b></td>
                <td className="num">{m(b.avg_sales)}</td><td className="num">{b.avg_staff}</td>
              </tr>
            ))}
            {p.over.map((b) => (
              <tr key={`o${b.dow}${b.from}`}>
                <td>{range(b)}</td>
                <td><b>Spare{b.spare ? ` ${b.spare}` : ''}</b></td>
                <td className="num">{m(b.avg_sales)}</td><td className="num">{b.avg_staff}</td>
              </tr>
            ))}
          </tbody>
        </table></div>
      )}

      {p.moves.length > 0 && (
        <div>
          <strong>Suggested shift moves</strong>
          <ul style={{ margin: '4px 0 0' }}>{p.moves.map((x, i) => <li key={i}>{x.text}</li>)}</ul>
          <p className="muted small" style={{ margin: '4px 0 0' }}>Suggestions only. Nothing on the rota changes until you change it.</p>
        </div>
      )}
    </section>
  );
}
