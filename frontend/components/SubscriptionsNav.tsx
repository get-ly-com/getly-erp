import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Overview', path: '/dashboard/subscriptions' },
  { name: 'Subscriptions', path: '/dashboard/subscriptions/list' },
  { name: 'Plans', path: '/dashboard/subscriptions/plans' },
  { name: 'Coupons', path: '/dashboard/subscriptions/coupons' },
  { name: 'Save offers', path: '/dashboard/subscriptions/save-offers' },
  { name: 'Rentals', path: '/dashboard/subscriptions/rentals' },
  { name: 'Rental items', path: '/dashboard/subscriptions/items' },
  { name: 'Franchise', path: '/dashboard/subscriptions/franchise' },
  { name: 'Door check-in', path: '/dashboard/subscriptions/door' },
  { name: 'Internet service', path: '/dashboard/subscriptions/isp' },
  { name: 'Payment retries', path: '/dashboard/subscriptions/retries' },
  { name: 'Billing health', path: '/dashboard/subscriptions/health' },
  { name: 'Recovery', path: '/dashboard/subscriptions/recovery' },
  { name: 'Pricing page', path: '/dashboard/subscriptions/pricing-page' },
  { name: 'Usage pricing', path: '/dashboard/subscriptions/usage-pricing' },
  { name: 'Plan features', path: '/dashboard/subscriptions/plan-features' },
  { name: 'What if', path: '/dashboard/subscriptions/what-if' },
  { name: 'Emails', path: '/dashboard/subscriptions/emails' },
  { name: 'Settings', path: '/dashboard/subscriptions/settings' }
];

export default function SubscriptionsNav() {
  const { pathname } = useRouter();
  // A subscription's own page belongs to the list
  const current = pathname === '/dashboard/subscriptions/[id]' ? '/dashboard/subscriptions/list' : pathname;
  return (
    <nav className="subnav" aria-label="Subscriptions">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''} aria-current={current === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}
