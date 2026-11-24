import Link from 'next/link';
import { useRouter } from 'next/router';
import navStyles from '@/styles/workforce.module.css';

export const SECTIONS = [
  { name: 'Overview', path: '/dashboard/workforce' },
  { name: 'Job requests', path: '/dashboard/workforce/requests' },
  { name: 'Contractors', path: '/dashboard/workforce/contractors' },
  { name: 'Engagements', path: '/dashboard/workforce/engagements' },
  { name: 'Rate cards', path: '/dashboard/workforce/rates' },
  { name: 'Settings', path: '/dashboard/workforce/settings' }
];

export default function WorkforceNav() {
  const { pathname } = useRouter();
  // A record's own page belongs to its list
  const current = pathname.endsWith('/[id]') ? pathname.replace('/[id]', '') : pathname;
  return (
    <nav className={`subnav ${navStyles.nav}`} aria-label="Hiring">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''} aria-current={current === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}
