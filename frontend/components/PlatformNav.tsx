import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Overview', path: '/saas/platform' },
  { name: 'Users & roles', path: '/saas/platform/users' },
  { name: 'Company setup', path: '/saas/platform/company' },
  { name: 'Integrations', path: '/saas/platform/integrations' },
  { name: 'Screen audit', path: '/saas/platform/screen-audit' },
  { name: 'SSO setup', path: '/saas/platform/sso-setup' }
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
