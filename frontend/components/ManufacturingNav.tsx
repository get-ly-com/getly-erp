import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Orders', path: '/saas/manufacturing' },
  { name: 'Planning', path: '/saas/manufacturing/planning' },
  { name: 'MRP run', path: '/saas/manufacturing/mrp' },
  { name: 'Shop-floor terminal', path: '/saas/manufacturing/terminal' },
  { name: 'Bills of materials', path: '/saas/manufacturing/boms' },
  { name: 'Routings', path: '/saas/manufacturing/routings' },
  { name: 'Capacity board', path: '/saas/manufacturing/capacity-board' },
  { name: 'Work centres', path: '/saas/manufacturing/work-centres' },
  { name: 'Quality', path: '/saas/manufacturing/quality' },
  { name: 'Maintenance', path: '/saas/manufacturing/maintenance' },
  { name: 'Sites and production', path: '/saas/manufacturing/resources' },
  { name: 'Operational readings', path: '/saas/manufacturing/readings' },
  { name: 'Energy sales', path: '/saas/manufacturing/energy' },
  { name: 'Oil and gas', path: '/saas/manufacturing/oil-gas' },
  { name: 'Mine operations', path: '/saas/manufacturing/mining' },
  { name: 'Reserves and returns', path: '/saas/manufacturing/reserves-returns' },
  { name: 'Repairs', path: '/saas/manufacturing/repairs' },
  { name: 'Lots and recall', path: '/saas/manufacturing/lots' },
  { name: 'Job work', path: '/saas/manufacturing/job-work' },
  { name: 'Price calculator', path: '/saas/manufacturing/price-calculator' },
  { name: 'Configurator', path: '/saas/manufacturing/configurator' }
];

export default function ManufacturingNav() {
  const { pathname } = useRouter();
  // An order's own page belongs to the order list
  const current = pathname === '/saas/manufacturing/orders/[id]' ? '/saas/manufacturing' : pathname;
  return (
    <nav className="subnav" aria-label="Manufacturing">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''} aria-current={current === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}
