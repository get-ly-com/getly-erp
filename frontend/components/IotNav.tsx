import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Overview', path: '/dashboard/iot' },
  { name: 'Devices', path: '/dashboard/iot/devices' },
  { name: 'Map', path: '/dashboard/iot/map' },
  { name: 'Rules', path: '/dashboard/iot/rules' },
  { name: 'Alerts', path: '/dashboard/iot/alerts' }
];

export default function IotNav() {
  const { pathname } = useRouter();
  // A device's own page belongs to the device list
  const current = pathname === '/dashboard/iot/[id]' ? '/dashboard/iot/devices' : pathname;
  return (
    <nav className="subnav" aria-label="Devices sections">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''}>{name}</Link>
      ))}
    </nav>
  );
}
