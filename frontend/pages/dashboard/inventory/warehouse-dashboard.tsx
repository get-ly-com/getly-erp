import Link from 'next/link';
import { useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav from '@/components/InventoryNav';
import { useProcure } from '@/components/OpsKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { formatDate } from '@/lib/api';
import styles from '@/styles/inventory.module.css';

// Warehouse dashboard (8161): how picking, packing and shipping went over the last 7, 30 or 90 days.
// Flow, speed, what is waiting and for how long, scan accuracy from the phone picker, short shipments, pickers,
// and a health score where every lost point says why. Read only.

type Why = { points: number; why: string };
type Dash = {
  days: number;
  flow: { made: number; picked: number; packed: number; shipped: number; cancelled: number };
  speed: { to_picked_hours: number | null; picked_to_shipped_hours: number | null };
  backlog: { stage: string; under_1_day: number; one_to_3_days: number; over_3_days: number }[];
  accuracy: { scans: number; right_item: number; wrong_item: number; over_quantity: number; unknown_code: number; right_pct: number | null };
  short_lines: { count: number; lines: { list: string; list_id: string; item: string; ordered: number; picked: number }[] };
  pickers: { name: string; scans: number; lists: number; right_pct: number }[];
  by_day: { day: string; picked: number; shipped: number }[];
  health: { score: number; why: Why[] };
};

const RANGES = [{ value: '7', label: '7 days' }, { value: '30', label: '30 days' }, { value: '90', label: '90 days' }];
const hours = (value: number | null) => (value === null || value === undefined ? '—' : value < 48 ? `${value} h` : `${Math.round(value / 24)} days`);
const tone = (score: number) => (score >= 80 ? 'good' : score >= 60 ? 'warn' : 'bad');

export default function WarehouseDashboard() {
  return <AppShell><WarehouseDashboardApp /></AppShell>;
}

function WarehouseDashboardApp() {
  const [days, setDays] = useState('30');
  const { data, error, reload } = useProcure<Dash>('wms8161_dashboard', { p_days: Number(days) });

  return (
    <div className="stack">
      <PageHead title="Warehouse dashboard" line="How picking, packing and shipping is going, what is waiting, and how accurate picking is." />
      <InventoryNav />
      <ErrorNotice title="Could not load the warehouse dashboard" message={error} onRetry={reload} />
      <Segmented label="Period" options={RANGES} value={days} onChange={setDays} />

      {!data ? <><SkeletonStats count={4} /><SkeletonTable rows={4} /></> : (
        <>
          <div className={styles.statRow}>
            <Stat label="Warehouse health" value={`${data.health.score} / 100`} tone={tone(data.health.score)} note="See why below" />
            <Stat label="Orders shipped" value={data.flow.shipped} note={`${data.flow.made} pick lists made`} spark={data.by_day.map((d) => d.shipped)} sparkLabel="Shipped per day" />
            <Stat label="Time to pick" value={hours(data.speed.to_picked_hours)} note="Half of lists were picked faster" />
            <Stat label="Right item scanned" value={data.accuracy.right_pct === null ? '—' : `${data.accuracy.right_pct}%`}
              tone={data.accuracy.right_pct === null ? undefined : data.accuracy.right_pct >= 98 ? 'good' : 'warn'} note={`${data.accuracy.scans} scans`} />
          </div>

          <div className="card stack">
            <h2>Why this score?</h2>
            {data.health.why.length === 0 ? <p className="muted">Nothing took points off: no old work waiting, no short shipments and picking is accurate.</p> : (
              <ul>{data.health.why.map((row, i) => <li key={i}><strong>{row.points ? `${row.points} points` : 'Note'}:</strong> {row.why}</li>)}</ul>
            )}
          </div>

          <div className="card stack">
            <h2>Waiting now</h2>
            {data.backlog.length === 0 ? <EmptyState compact tone="done" icon="inventory" title="Nothing waiting" line="Every pick list is shipped or cancelled." /> : (
              <div className="table-wrap"><table>
                <thead><tr><th>Stage</th><th>Under 1 day</th><th>1 to 3 days</th><th>Over 3 days</th></tr></thead>
                <tbody>{data.backlog.map((row) => (
                  <tr key={row.stage}><td>{row.stage}</td><td>{row.under_1_day}</td><td>{row.one_to_3_days}</td>
                    <td style={row.over_3_days ? { color: 'var(--bad, #cf222e)', fontWeight: 600 } : undefined}>{row.over_3_days}</td></tr>
                ))}</tbody>
              </table></div>
            )}
            <p className="muted small">Time counts from when the list reached that stage. <Link href="/dashboard/inventory/shipping">Open Pick, pack and ship</Link></p>
          </div>

          <div className="card stack">
            <h2>Flow in the last {data.days} days</h2>
            <div className={styles.statRow}>
              <Stat label="Lists made" value={data.flow.made} />
              <Stat label="Picked" value={data.flow.picked} spark={data.by_day.map((d) => d.picked)} sparkLabel="Picked per day" />
              <Stat label="Packed" value={data.flow.packed} />
              <Stat label="Shipped" value={data.flow.shipped} />
              <Stat label="Picked to shipped" value={hours(data.speed.picked_to_shipped_hours)} note="Typical wait" />
            </div>
          </div>

          <div className="card stack">
            <h2>Scan checks</h2>
            {data.accuracy.scans === 0 ? (
              <EmptyState compact icon="inventory" title="No scans yet" line="Pick with the phone picker and every scan is checked here." />
            ) : (
              <div className={styles.statRow}>
                <Stat label="Right item" value={data.accuracy.right_item} tone="good" />
                <Stat label="Wrong item" value={data.accuracy.wrong_item} tone={data.accuracy.wrong_item ? 'bad' : undefined} />
                <Stat label="Too many" value={data.accuracy.over_quantity} tone={data.accuracy.over_quantity ? 'warn' : undefined} />
                <Stat label="Unknown code" value={data.accuracy.unknown_code} tone={data.accuracy.unknown_code ? 'warn' : undefined} />
              </div>
            )}
            <p className="muted small"><Link href="/dashboard/inventory/pick-mobile">Open the phone picker</Link></p>
          </div>

          {data.pickers.length > 0 && (
            <div className="card stack">
              <h2>Pickers</h2>
              <div className="table-wrap"><table>
                <thead><tr><th>Person</th><th>Scans</th><th>Pick lists</th><th>Right item</th></tr></thead>
                <tbody>{data.pickers.map((row, i) => <tr key={i}><td>{row.name}</td><td>{row.scans}</td><td>{row.lists}</td><td>{row.right_pct}%</td></tr>)}</tbody>
              </table></div>
            </div>
          )}

          <div className="card stack">
            <h2>Shipped short</h2>
            {data.short_lines.count === 0 ? <p className="muted">No lines went out with fewer than ordered.</p> : (
              <div className="table-wrap"><table>
                <thead><tr><th>Pick list</th><th>Item</th><th>Ordered</th><th>Picked</th></tr></thead>
                <tbody>{data.short_lines.lines.map((row, i) => (
                  <tr key={i}><td><Link href={`/dashboard/inventory/shipping/${row.list_id}`}>{row.list}</Link></td><td>{row.item}</td><td>{row.ordered}</td><td>{row.picked}</td></tr>
                ))}</tbody>
              </table></div>
            )}
          </div>
          <p className="muted small">As of {formatDate(new Date().toISOString())}.</p>
        </>
      )}
    </div>
  );
}
