import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Jobs', path: '/saas/field' },
  { name: 'Estimates', path: '/saas/field/estimates' },
  { name: 'Estimate follow-ups', path: '/saas/field/estimate-follow-ups' },
  { name: 'Online booking', path: '/saas/field/booking' },
  { name: 'Price book', path: '/saas/field/price-book' },
  { name: 'Equipment', path: '/saas/field/equipment' },
  { name: 'Dispatch', path: '/saas/field/dispatch' },
  { name: 'Routes', path: '/saas/field/routes' },
  { name: 'Live map', path: '/saas/field/live-map' },
  { name: 'My day', path: '/saas/field/my-jobs' },
  { name: 'Proof of delivery', path: '/saas/field/deliver' },
  { name: 'Vehicles', path: '/saas/field/vehicles' },
  { name: 'Fleet', path: '/saas/field/fleet' },
  { name: 'Fleet tools', path: '/saas/field/fleet-tools' },
  { name: 'Transport', path: '/saas/field/transport' },
  { name: 'Aircraft', path: '/saas/field/aircraft' },
  { name: 'Aircraft tools', path: '/saas/field/aircraft-tools' },
  { name: 'Agreements', path: '/saas/field/agreements' },
  { name: 'Workshop', path: '/saas/field/workshop' },
  { name: 'Repair orders', path: '/saas/field/repair-orders' },
  { name: 'Car sales', path: '/saas/field/dealer' },
  { name: 'Car sales tools', path: '/saas/field/dealer-tools' },
  { name: 'Reports', path: '/saas/field/reports' },
  { name: 'Settings', path: '/saas/field/settings' }
];

export default function FieldNav() {
  const { pathname } = useRouter();
  // A job's own page belongs to the job list
  const current = pathname === '/saas/field/jobs/[id]' ? '/saas/field' : pathname === '/saas/field/deal' ? '/saas/field/dealer' : pathname;
  return (
    <nav className="subnav" aria-label="Field service">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''} aria-current={current === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}
