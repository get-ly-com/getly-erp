import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Overview', path: '/saas/partners' },
  { name: 'Partners', path: '/saas/partners/list' },
  { name: 'Deal registrations', path: '/saas/partners/registrations' },
  { name: 'Share leads', path: '/saas/partners/leads' },
  { name: 'Commissions', path: '/saas/partners/commissions' },
  { name: 'Affiliate links', path: '/saas/partners/affiliates' },
  { name: 'Sellers', path: '/saas/partners/sellers' },
  { name: 'Marketplace orders', path: '/saas/partners/orders' },
  { name: 'Apps', path: '/saas/partners/apps' },
  { name: 'Settings', path: '/saas/partners/settings' }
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
