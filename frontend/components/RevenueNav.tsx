import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Contracts', path: '/saas/revenue' },
  { name: 'Waterfall', path: '/saas/revenue/waterfall' },
  { name: 'Orders', path: '/saas/revenue/orders' },
  { name: 'Fulfilment', path: '/saas/revenue/fulfilment' },
  { name: 'Returns', path: '/saas/revenue/returns' },
  { name: 'Selling prices', path: '/saas/revenue/selling-prices' },
  { name: 'Usage', path: '/saas/revenue/usage' }
];

export default function RevenueNav() {
  const { pathname } = useRouter();
  // A contract's own page belongs to the list
  const current = pathname.startsWith('/saas/revenue/contracts/') ? '/saas/revenue' : pathname;
  return (
    <nav className="subnav" aria-label="Revenue">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''} aria-current={current === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}
