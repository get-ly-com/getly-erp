import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Overview', path: '/dashboard/portal' },
  { name: 'Help articles', path: '/dashboard/portal/help' },
  { name: 'Customer questions', path: '/dashboard/portal/questions' },
  { name: 'Feedback', path: '/dashboard/portal/feedback' },
  { name: 'Look and welcome', path: '/dashboard/portal/look' }
];

export default function PortalNav() {
  const { pathname } = useRouter();
  return (
    <nav className="subnav" aria-label="Customer portal sections">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={pathname === path ? 'active' : ''} aria-current={pathname === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}
