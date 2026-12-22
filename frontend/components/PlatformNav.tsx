import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Overview', path: '/dashboard/platform' },
  { name: 'Users & roles', path: '/dashboard/platform/users' },
  { name: 'Company setup', path: '/dashboard/platform/company' },
  { name: 'Integrations', path: '/dashboard/platform/integrations' },
  { name: 'Visitor blocking', path: '/dashboard/platform/visitor-blocking' },
  { name: 'Distribution', path: '/dashboard/platform/distribution' },
  { name: 'Screen audit', path: '/dashboard/platform/screen-audit' },
  { name: 'Books check', path: '/dashboard/platform/books-check' },
  { name: 'SSO setup', path: '/dashboard/platform/sso-setup' }
];

export default function PlatformNav() {
  const { pathname } = useRouter();

  return (
    <nav className="subnav" aria-label="Platform">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={pathname === path ? 'active' : ''} aria-current={pathname === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}
