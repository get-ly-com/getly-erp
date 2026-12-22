import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Backups', path: '/dashboard/backups' },
  { name: 'Restore', path: '/dashboard/backups/restore' },
  { name: 'Storage', path: '/dashboard/backups/storage' },
  { name: 'Schedule and settings', path: '/dashboard/backups/settings' },
  { name: 'Log', path: '/dashboard/backups/log' }
];

export default function BackupsNav() {
  const { pathname } = useRouter();
  return (
    <nav className="subnav" aria-label="Backups">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={pathname === path ? 'active' : ''} aria-current={pathname === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}
