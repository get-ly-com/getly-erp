import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Overview', path: '/saas/subscriptions' },
  { name: 'Subscriptions', path: '/saas/subscriptions/list' },
  { name: 'Plans', path: '/saas/subscriptions/plans' },
  { name: 'Coupons', path: '/saas/subscriptions/coupons' },
  { name: 'Save offers', path: '/saas/subscriptions/save-offers' },
  { name: 'Rentals', path: '/saas/subscriptions/rentals' },
  { name: 'Rental items', path: '/saas/subscriptions/items' },
  { name: 'Franchise', path: '/saas/subscriptions/franchise' },
  { name: 'Door check-in', path: '/saas/subscriptions/door' },
  { name: 'Internet service', path: '/saas/subscriptions/isp' },
  { name: 'Emails', path: '/saas/subscriptions/emails' },
  { name: 'Settings', path: '/saas/subscriptions/settings' }
];

export default function SubscriptionsNav() {
  const { pathname } = useRouter();
  // A subscription's own page belongs to the list
  const current = pathname === '/saas/subscriptions/[id]' ? '/saas/subscriptions/list' : pathname;
  return (
    <nav className="subnav" aria-label="Subscriptions">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''} aria-current={current === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}
