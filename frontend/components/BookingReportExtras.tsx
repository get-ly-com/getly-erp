import { BarChart } from '@/components/ui/DataViz';
import { Stars } from '@/components/BookingExtras';
import { dayLabel } from '@/components/SchedulerNav';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import s from '@/styles/scheduler.module.css';

// Extra parts of the booking reports (migration 9100): the trend by month, reviews and the CSV file.

const count = (n: number) => new Intl.NumberFormat().format(n || 0);
const monthName = (month: string) => new Date(`${month.slice(0, 7)}-01T00:00:00Z`).toLocaleDateString(undefined, { month: 'short', year: 'numeric', timeZone: 'UTC' });

export function BookingTrend({ months }: { months?: any[] }) {
  if (!months || months.length < 2) return null;
  return (
    <div className="card">
      <h2>By month</h2>
      <BarChart label="Bookings by month" fmt={count} axisFmt={count}
        summary={<>Hover or tab to a bar to see a month.</>}
        rows={months.map((row) => ({
          key: row.month, label: monthName(row.month), value: Number(row.booked),
          detail: `${count(row.cancelled)} cancelled, ${count(row.no_show)} no-shows`
        }))} />
    </div>
  );
}

export function BookingReviews({ data }: { data: any }) {
  if (!data || !Number(data.reviews)) return null;
  return (
    <div className="card table-wrap">
      <h2>Reviews</h2>
      <p className={s.headline}><span className={s.num}>{Number(data.rating).toFixed(1)}</span> out of 5 from <span className={s.num}>{count(data.reviews)}</span> {Number(data.reviews) === 1 ? 'review' : 'reviews'}</p>
      <table>
        <caption className="sr-only">Average review by person</caption>
        <thead><tr><th>Person</th><th className="num">Average</th><th className="num">Reviews</th></tr></thead>
        <tbody>
          {data.by_staff.map((row: any) => (
            <tr key={row.name}><td className="wrap">{row.name}</td><td className="num">{Number(row.rating).toFixed(1)}</td><td className="num">{count(row.reviews)}</td></tr>
          ))}
        </tbody>
      </table>
      <h3 style={{ marginTop: 16 }}>Latest</h3>
      <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0, gap: 12 }}>
        {data.latest.map((row: any) => (
          <li key={row.booking_id}>
            <Stars value={row.rating} /> <strong>{row.customer_name}</strong>
            <span className="muted">, {row.service_name} with {row.staff_name}, {dayLabel(String(row.at).slice(0, 10))}</span>
            {row.comment && <div className="wrap">{row.comment}</div>}
          </li>
        ))}
      </ul>
    </div>
  );
}

const COLUMNS: [string, string][] = [
  ['date', 'Date'], ['start', 'Start'], ['end', 'End'], ['service', 'Service'], ['staff', 'With'],
  ['customer_name', 'Customer'], ['customer_email', 'Email'], ['customer_phone', 'Phone'], ['people', 'People'],
  ['status', 'Status'], ['approval', 'Approval'], ['attendance', 'Attendance'], ['source', 'Booked by'],
  ['campaign', 'Campaign'], ['cancel_reason', 'Cancel reason'], ['rating', 'Rating'], ['comment', 'Review']
];

export async function exportBookings(from: string, to: string) {
  const rows: any = await rpc('scheduler', 'bookings_export', { p_from: from, p_to: to });
  if (!rows?.length) throw new Error('There are no bookings in these dates to download');
  await downloadCsv(`bookings-${from}-to-${to}.csv`, [
    COLUMNS.map(([, title]) => title),
    ...rows.map((row: any) => COLUMNS.map(([key]) => row[key] ?? ''))
  ]);
}
