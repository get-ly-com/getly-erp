import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Overview', path: '/saas/iot' },
  { name: 'Devices', path: '/saas/iot/devices' },
  { name: 'Map', path: '/saas/iot/map' },
  { name: 'Rules', path: '/saas/iot/rules' },
  { name: 'Alerts', path: '/saas/iot/alerts' }
];

export default function IotNav() {
  const { pathname } = useRouter();
  // A device's own page belongs to the device list
  const current = pathname === '/saas/iot/[id]' ? '/saas/iot/devices' : pathname;
  return (
    <nav className="subnav" aria-label="Devices sections">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''}>{name}</Link>
      ))}
    </nav>
  );
}
