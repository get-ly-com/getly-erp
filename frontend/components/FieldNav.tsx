import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Jobs', path: '/dashboard/field' },
  { name: 'Today', path: '/dashboard/field/today' },
  { name: 'Estimates', path: '/dashboard/field/estimates' },
  { name: 'Estimate follow-ups', path: '/dashboard/field/estimate-follow-ups' },
  { name: 'Online booking', path: '/dashboard/field/booking' },
  { name: 'Price book', path: '/dashboard/field/price-book' },
  { name: 'Equipment', path: '/dashboard/field/equipment' },
  { name: 'Dispatch', path: '/dashboard/field/dispatch' },
  { name: 'Plan my day', path: '/dashboard/field/plan-day' },
  { name: 'Shifts', path: '/dashboard/field/shifts' },
  { name: 'Crews', path: '/dashboard/field/crews' },
  { name: 'Parts requests', path: '/dashboard/field/parts-requests' },
  { name: 'Routes', path: '/dashboard/field/routes' },
  { name: 'Live map', path: '/dashboard/field/live-map' },
  { name: 'My day', path: '/dashboard/field/my-jobs' },
  { name: 'Proof of delivery', path: '/dashboard/field/deliver' },
  { name: 'Vehicles', path: '/dashboard/field/vehicles' },
  { name: 'Fleet', path: '/dashboard/field/fleet' },
  { name: 'Fleet tools', path: '/dashboard/field/fleet-tools' },
  { name: 'Transport', path: '/dashboard/field/transport' },
  { name: 'Carrier rates', path: '/dashboard/field/carriers' },
  { name: 'Freight bill check', path: '/dashboard/field/freight-bills' },
  { name: 'Drivers', path: '/dashboard/field/drivers' },
  { name: 'Logistics report', path: '/dashboard/field/logistics' },
  { name: 'Aircraft', path: '/dashboard/field/aircraft' },
  { name: 'Aircraft tools', path: '/dashboard/field/aircraft-tools' },
  { name: 'Agreements', path: '/dashboard/field/agreements' },
  { name: 'Service plans', path: '/dashboard/field/plans' },
  { name: 'Certificates', path: '/dashboard/field/certificates' },
  { name: 'Checklists', path: '/dashboard/field/checklists' },
  { name: 'Machine alerts', path: '/dashboard/field/machine-alerts' },
  { name: 'Contractors and portals', path: '/dashboard/field/contractors' },
  { name: 'Workshop', path: '/dashboard/field/workshop' },
  { name: 'Repair orders', path: '/dashboard/field/repair-orders' },
  { name: 'Car sales', path: '/dashboard/field/dealer' },
  { name: 'Car sales tools', path: '/dashboard/field/dealer-tools' },
  { name: 'Reports', path: '/dashboard/field/reports' },
  { name: 'Settings', path: '/dashboard/field/settings' }
];

export default function FieldNav() {
  const { pathname } = useRouter();
  // A job's own page belongs to the job list
  const current = pathname === '/dashboard/field/jobs/[id]' ? '/dashboard/field' : pathname === '/dashboard/field/deal' ? '/dashboard/field/dealer' : pathname;
  return (
    <nav className="subnav" aria-label="Field service">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''} aria-current={current === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}
