import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Orders', path: '/dashboard/manufacturing' },
  { name: 'Planning', path: '/dashboard/manufacturing/planning' },
  { name: 'MRP run', path: '/dashboard/manufacturing/mrp' },
  { name: 'Shop-floor terminal', path: '/dashboard/manufacturing/terminal' },
  { name: 'Bills of materials', path: '/dashboard/manufacturing/boms' },
  { name: 'Routings', path: '/dashboard/manufacturing/routings' },
  { name: 'Capacity board', path: '/dashboard/manufacturing/capacity-board' },
  { name: 'Work centres', path: '/dashboard/manufacturing/work-centres' },
  { name: 'Quality', path: '/dashboard/manufacturing/quality' },
  { name: 'Problems and fixes', path: '/dashboard/manufacturing/quality-issues' },
  { name: 'Quality audits', path: '/dashboard/manufacturing/quality-audits' },
  { name: 'Quality costs', path: '/dashboard/manufacturing/quality-costs' },
  { name: 'Maintenance', path: '/dashboard/manufacturing/maintenance' },
  { name: 'Sites and production', path: '/dashboard/manufacturing/resources' },
  { name: 'Operational readings', path: '/dashboard/manufacturing/readings' },
  { name: 'Energy sales', path: '/dashboard/manufacturing/energy' },
  { name: 'Oil and gas', path: '/dashboard/manufacturing/oil-gas' },
  { name: 'Mine operations', path: '/dashboard/manufacturing/mining' },
  { name: 'Reserves and returns', path: '/dashboard/manufacturing/reserves-returns' },
  { name: 'Repairs', path: '/dashboard/manufacturing/repairs' },
  { name: 'Lots and recall', path: '/dashboard/manufacturing/lots' },
  { name: 'Job work', path: '/dashboard/manufacturing/job-work' },
  { name: 'Price calculator', path: '/dashboard/manufacturing/price-calculator' },
  { name: 'Configurator', path: '/dashboard/manufacturing/configurator' }
];

export default function ManufacturingNav() {
  const { pathname } = useRouter();
  // An order's own page belongs to the order list
  const current = pathname === '/dashboard/manufacturing/orders/[id]' ? '/dashboard/manufacturing' : pathname;
  return (
    <nav className="subnav" aria-label="Manufacturing">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''} aria-current={current === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}
