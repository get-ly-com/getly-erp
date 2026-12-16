import { useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { Table } from '@/components/ToolKit';
import { money } from '@/lib/api';

// Logistics report (8213): revenue, cost, margin and cost per km by vehicle, route, customer and carrier.
export default function Logistics() {
  return <AppShell><LogisticsApp /></AppShell>;
}

const iso = (d: Date) => d.toISOString().slice(0, 10);
const km = (n: any) => `${Number(n || 0).toLocaleString()} km`;

function LogisticsApp() {
  const today = new Date();
  const [from, setFrom] = useState(iso(new Date(today.getFullYear(), today.getMonth() - 2, 1)));
  const [to, setTo] = useState(iso(today));
  const { data, error, reload } = useRpc<any>('field', 'lg_analytics', { p_from: from, p_to: to }, !from || !to);
  const t = data?.totals;
  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head"><div><h1>Logistics report</h1>
        <p className="muted">What each truck, route and customer earns after trip costs and fuel, and what you spend with each carrier.</p></div></div>
      <div className="card form-grid">
        <label>From<input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
        <label>To<input type="date" value={to} onChange={(e) => setTo(e.target.value)} /></label>
      </div>
      <ErrorNotice message={error} onRetry={reload} />
      {!data && !error && <SkeletonTable rows={4} columns={5} />}
      {data && Number(t?.trips) === 0 && (data.carriers || []).length === 0 && (
        <EmptyState icon="analytics" title="Nothing in this range" line="Finished trips and carrier bills in these dates will show here." />
      )}
      {data && (Number(t?.trips) > 0 || (data.carriers || []).length > 0) && (
        <>
          <div className="row">
            {[['Trips done', t.trips], ['Revenue', money(t.revenue)], ['Distance', km(t.km)], ['Fuel', money(t.fuel)],
              ['Our running cost', money(t.own_cost)], ['Margin', money(t.margin)], ['Cost per km', t.cost_per_km != null ? money(t.cost_per_km) : '-']]
              .map(([l, v]) => <div key={String(l)} className="card"><span className="muted small">{l}</span><div><strong>{v}</strong></div></div>)}
          </div>
          <Section title="By vehicle" rows={data.vehicles} cols={[
            ['name', 'Vehicle'], ['trips', 'Trips'], ['revenue', 'Revenue', (r) => money(r.revenue)], ['km', 'Distance', (r) => km(r.km), true],
            ['cost', 'Cost incl. fuel', (r) => money(r.cost), true], ['margin', 'Margin', (r) => money(r.margin)],
            ['cost_per_km', 'Cost per km', (r) => (r.cost_per_km != null ? money(r.cost_per_km) : '-'), true],
            ['why', 'Why?', (r) => <span className="muted small">{r.why || ''}</span>]]} />
          <Section title="By route" rows={data.lanes} cols={[
            ['name', 'Route'], ['trips', 'Trips'], ['revenue', 'Revenue', (r) => money(r.revenue)], ['km', 'Distance', (r) => km(r.km), true],
            ['margin', 'Margin before fuel', (r) => money(r.margin)], ['why', 'Why?', (r) => <span className="muted small">{r.why || ''}</span>]]} />
          <Section title="By customer" rows={data.customers} cols={[
            ['name', 'Customer'], ['trips', 'Trips'], ['revenue', 'Revenue', (r) => money(r.revenue)], ['margin', 'Margin before fuel', (r) => money(r.margin)]]} />
          <Section title="Carrier spend" rows={data.carriers} cols={[
            ['name', 'Carrier'], ['bills', 'Bills'], ['spend', 'Spend', (r) => money(r.spend || 0)],
            ['disputed', 'Disputed', (r) => money(r.disputed || 0), true], ['flagged', 'Flagged by the bill check']]} />
        </>
      )}
    </div>
  );
}

function Section({ title, rows, cols }: { title: string; rows: any[]; cols: any[] }) {
  return (
    <div className="card stack">
      <strong>{title}</strong>
      <Table rows={rows || []} cols={cols} empty="Nothing in this range." />
    </div>
  );
}
