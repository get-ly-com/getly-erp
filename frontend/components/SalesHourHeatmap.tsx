import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Sales by hour heatmap (migration 7470): average register sales by weekday and hour over the last 12 weeks, in the
// company's own time zone, with opening hours to trim, peak runs to staff and quiet days. Owners, admins and accountants;
// hides itself for anyone else, when there is not enough trade, or until 7470 is applied.

type Cell = { dow: number; hour: number; sales: number; orders: number; weeks_seen: number; usual: boolean; index: number; share_of_day: number | null };
type Trim = { dow: number; text: string; hours: number; sales_at_stake: number };
type Peak = { dow: number; from: number; to: number; hours: number; avg_sales: number; index: number; share_of_week: number };
type Quiet = { dow: number; sales: number; vs_average: number };
type Day = { dow: number; open: number | null; close: number | null; sales: number };
type Heat = {
  status: 'ok' | 'no_sales'; tz: string; from: string; to: string; weeks: number; currency: string; sentence: string;
  avg_hour_sales: number; thresholds: { trim_share: number; peak_index: number; quiet_day: number; usual_weeks: number };
  cells: Cell[]; days: Day[]; trim: Trim[]; peaks: Peak[]; quiet_days: Quiet[];
};

const DAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const hh = (h: number) => `${String(h % 24).padStart(2, '0')}:00`;

// Shade by index against the average trading hour: 0 = none, 2+ = full.
const shade = (index: number) => `rgba(37, 99, 235, ${Math.min(Math.max(index, 0) / 2, 1) * 0.55 + 0.05})`;

export default function SalesHourHeatmap() {
  const [h, setH] = useState<Heat | null>(null);
  useEffect(() => {
    let live = true;
    rpc<Heat>('analytics', 'hh7470_heatmap').then((d) => live && setH(d)).catch(() => live && setH(null));
    return () => { live = false; };
  }, []);

  if (!h || h.status !== 'ok' || h.cells.length === 0) return null;

  const m = (v: number) => compactMoney(Number(v) || 0, h.currency);
  const byKey = new Map(h.cells.map((c) => [`${c.dow}:${c.hour}`, c]));
  const hours = h.cells.map((c) => c.hour);
  const first = Math.min(...hours);
  const rows = Array.from({ length: Math.max(...hours) - first + 1 }, (_, i) => first + i);
  const th = h.thresholds;

  return (
    <section className="card stack" id="hour-heatmap" aria-label="Sales by hour">
      <h3 style={{ margin: 0 }}>Sales by hour</h3>
      <p style={{ margin: 0 }}>{h.sentence}</p>
      <p className="muted small" style={{ margin: 0 }}>
        Average register sales a week for each hour, last {h.weeks} weeks ({h.from} to {h.to}), {h.tz} time. An average trading hour sells {m(h.avg_hour_sales)}.
      </p>

      <div className="table-wrap"><table>
        <thead><tr><th>Hour</th>{DAYS.map((d) => <th key={d} className="num">{d}</th>)}</tr></thead>
        <tbody>{rows.map((r) => (
          <tr key={r}>
            <td>{hh(r)}</td>
            {DAYS.map((_, i) => {
              const c = byKey.get(`${i + 1}:${r}`);
              if (!c) return <td key={i} className="num muted">·</td>;
              return (
                <td key={i} className="num small" style={{ background: shade(Number(c.index)), opacity: c.usual ? 1 : 0.6 }}
                  title={`${DAYS[i]} ${hh(r)}: ${m(c.sales)} a week, ${c.orders} orders, a sale in ${c.weeks_seen} of ${h.weeks} weeks`}>
                  {m(c.sales)}
                </td>
              );
            })}
          </tr>
        ))}</tbody>
      </table></div>
      <p className="muted small" style={{ margin: 0 }}>
        Darker is busier. Faded boxes had a sale in fewer than {th.usual_weeks} of the {h.weeks} weeks.
      </p>

      {h.peaks.length > 0 && (
        <div>
          <strong>Busiest hours: put the most people on</strong>
          <ul style={{ margin: '4px 0 0' }}>{h.peaks.slice(0, 5).map((p) => (
            <li key={`${p.dow}-${p.from}`}>
              {DAYS[p.dow - 1]} {hh(p.from)} to {hh(p.to)}: {m(p.avg_sales)} an hour, {p.index} times average, {Math.round(p.share_of_week * 100)}% of the week
            </li>
          ))}</ul>
        </div>
      )}

      {h.trim.length > 0 && (
        <div>
          <strong>Hours that barely sell</strong>
          <ul style={{ margin: '4px 0 0' }}>{h.trim.map((t) => <li key={t.dow}>{t.text}</li>)}</ul>
          <p className="muted small" style={{ margin: '4px 0 0' }}>
            An edge hour is listed when it brings in under {Math.round(th.trim_share * 100)}% of that day&apos;s sales. Suggestions only.
          </p>
        </div>
      )}

      {h.quiet_days.length > 0 && (
        <p className="small" style={{ margin: 0 }}>
          Quiet days: {h.quiet_days.map((q) => `${DAYS[q.dow - 1]} (${Math.round(q.vs_average * 100)}% of an average day)`).join(', ')}. A shorter day may suit them.
        </p>
      )}
    </section>
  );
}
