import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Overview', path: '/dashboard/partners' },
  { name: 'Partners', path: '/dashboard/partners/list' },
  { name: 'Deal registrations', path: '/dashboard/partners/registrations' },
  { name: 'Share leads', path: '/dashboard/partners/leads' },
  { name: 'Commissions', path: '/dashboard/partners/commissions' },
  { name: 'Affiliate links', path: '/dashboard/partners/affiliates' },
  { name: 'Sellers', path: '/dashboard/partners/sellers' },
  { name: 'Marketplace orders', path: '/dashboard/partners/orders' },
  { name: 'Apps', path: '/dashboard/partners/apps' },
  { name: 'Settings', path: '/dashboard/partners/settings' }
];

export default function PartnersNav() {
  const { pathname } = useRouter();
  return (
    <nav className="subnav" aria-label="Partners">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={pathname === path ? 'active' : ''} aria-current={pathname === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}
