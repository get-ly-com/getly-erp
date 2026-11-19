import Link from 'next/link';
import { useRouter } from 'next/router';
import navStyles from '@/styles/workforce.module.css';

export const SECTIONS = [
  { name: 'Overview', path: '/saas/workforce' },
  { name: 'Job requests', path: '/saas/workforce/requests' },
  { name: 'Contractors', path: '/saas/workforce/contractors' },
  { name: 'Engagements', path: '/saas/workforce/engagements' },
  { name: 'Rate cards', path: '/saas/workforce/rates' },
  { name: 'Settings', path: '/saas/workforce/settings' }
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
