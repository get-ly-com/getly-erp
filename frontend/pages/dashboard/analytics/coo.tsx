import AppShell from '@/components/AppShell';
import { Stat } from '@/components/PlanningKit';
import RoleView from '@/components/RoleView';
import { money } from '@/lib/planning';

// COO view (migration 938): orders, production, field jobs, support, suppliers and stock in one place, with
// operations alerts, the operations part of the 90-day plan (measured live) and the COO's reports.

const n = (v: unknown) => (v === undefined || v === null || v === '' ? undefined : Number(v));
const count = (v: unknown) => (n(v) === undefined ? '—' : Number(v).toLocaleString());
const bad = (v: unknown) => (n(v) === undefined ? undefined : Number(v) > 0 ? 'bad' as const : 'good' as const);
const hours = (v: unknown) => { const h = n(v); if (h === undefined) return '—'; if (h < 1) return 'Under 1 hour'; if (h < 48) return `${h} hours`; return `${Math.round(h / 24)} days`; };

export default function CooPage() {
  return (
    <AppShell>
      <RoleView fn="coo_overview" title="COO view" role="COO" scope="ops" planTitle="Operations plan, next 90 days"
        line="What is stuck, late or running low across orders, production, field work, support, suppliers and stock."
        clear="Nothing is stuck, late or running low"
        render={(m, base) => {
          const y = n(m.yield_pct); const ns = n(m.noshow_pct_30d); const ftf = n(m.first_time_fix_pct);
          return (
            <>
              <div className="stats">
                <Stat label="Paid orders not shipped" value={count(m.orders_stuck)} tone={bad(m.orders_stuck)} note="More than 2 days after payment" />
                <Stat label="Time to ship" value={hours(m.fulfilment_hours)} note={`Average, last 30 days · ${count(m.orders_30d)} orders`} />
                <Stat label="Late production orders" value={count(m.production_late)} tone={bad(m.production_late)} note="Past their due date" />
                <Stat label="Production yield" value={y === undefined ? '—' : `${y}%`} tone={y === undefined ? undefined : y < 95 ? 'warn' : 'good'} note="Good units out of all made, 90 days" />
              </div>
              <div className="stats">
                <Stat label="Field jobs overdue" value={count(m.jobs_overdue)} tone={bad(m.jobs_overdue)} note={ftf === undefined ? 'Past resolve-by time' : `First-time fix ${ftf}%`} />
                <Stat label="Tickets older than a week" value={count(m.tickets_old)} tone={bad(m.tickets_old)} note={`${count(m.sla_misses_30d)} first-response targets missed, 30 days`} />
                <Stat label="Late supplier orders" value={count(m.pos_overdue)} tone={bad(m.pos_overdue)} note="Past the promised date, not received" />
                <Stat label="Items to reorder" value={count(m.reorder_items)} tone={Number(m.reorder_items || 0) > 0 ? 'warn' : 'good'} note="At or below their reorder level" />
              </div>
              <div className="stats">
                <Stat label="Slow stock" value={money(n(m.slow_stock_value), base)} tone={Number(m.slow_stock_value || 0) > 0 ? 'warn' : undefined} note="Nothing out in 90 days" />
                <Stat label="No-shows, 30 days" value={ns === undefined ? '—' : `${ns}%`} tone={ns === undefined ? undefined : ns > 5 ? 'warn' : 'good'} note="Share of bookings" />
              </div>
            </>
          );
        }} />
    </AppShell>
  );
}
